// DeckStore 的真实现：把 Session（连接）、TrackpadDriver（手势）、KeyEngine（键盘）接到 DeckStore 的状态上。
// 类名与 DeckStore 调用的方法签名不许改（S1 契约）。
import Foundation

/// 可注入的依赖：App 用默认（钥匙串、主队列、URLSession），单测换成内存/假时钟/假传输。
@MainActor
struct DeckDeps {
    var creds: CredentialStore
    var scheduler: Scheduler
    /// 墙钟毫秒（ts、rtt 用）
    var nowMs: () -> Double
    /// 单调秒（修饰键双击判定用）
    var uptime: () -> Double
    var makeTransport: (Session.Target) -> WSTransport

    static func live() -> DeckDeps {
        if let o = testOverride { return o() }
        return live(creds: KeychainCredentialStore())
    }

    /// 真依赖，凭据存哪儿由调用方定
    static func live(creds: CredentialStore) -> DeckDeps {
        DeckDeps(creds: creds, scheduler: MainQueueScheduler(),
                 nowMs: { Date().timeIntervalSince1970 * 1000 },
                 uptime: { ProcessInfo.processInfo.systemUptime },
                 makeTransport: { URLSessionTransport(hostPort: $0.host, fp: $0.fp) })
    }

    /// 单测钩子：设了之后 DeckStore(platform:) 用它造依赖（内存钥匙串、假时钟、假传输）
    static var testOverride: (() -> DeckDeps)? = nil
}

@MainActor
final class DeckStoreImpl {
    unowned let store: DeckStore
    let platform: String
    let trackpad: TrackpadDriver
    let session: Session
    let keys: KeyEngine
    let deps: DeckDeps

    private var started = false
    private var rev: Int? = nil
    private var iconCache: [String: Data] = [:]
    private var sysOn = false
    /// 已发出、等 action.result 的动作：request_id → (busy 键, 按钮名, 超时定时器)
    private var pendingActions: [String: (key: String, label: String, timer: Cancellable)] = [:]
    /// 已发出、还没被 pong 确认的文字和那个 ping 的 ts（§10：pong 按顺序回，ts 回显）
    private var pendingText: (text: String, pingTs: Double)? = nil
    private var noticeTimer: Cancellable?
    static let actionTimeout = 5.0
    static let noticeSeconds = 4.0

    convenience init(store: DeckStore, platform: String) {
        self.init(store: store, platform: platform, deps: .live())
    }

    init(store: DeckStore, platform: String, deps: DeckDeps) {
        self.store = store
        self.platform = platform
        self.deps = deps
        self.trackpad = TrackpadDriver()
        self.session = Session(creds: deps.creds, scheduler: deps.scheduler, nowMs: deps.nowMs,
                               makeTransport: deps.makeTransport)
        self.keys = KeyEngine(scheduler: deps.scheduler, now: deps.uptime)
        session.client = ["name": platform == "macos" ? "Mac" : "iPhone", "platform": platform, "ua": "PocketDeck/0.2"]
        session.screen = ["w": 0, "h": 0, "dpr": 1, "orientation": "portrait", "max_touch": platform == "ios" ? 5 : 10]
        wire()
        let c = deps.creds.load()
        store.pairedHostName = c.map { $0.hostName ?? PairLink.hostName(of: $0.host) }
        store.conn = c == nil ? .unpaired : .connecting
        store.mods = keys.mods
    }

    private func wire() {
        trackpad.send = { [weak self] m in self?.sendPointer(m) }
        trackpad.sens = { [weak self] in self?.store.sensitivity ?? 1 }
        trackpad.feedback = { [weak self] f in
            self?.store.onTrackpad(f)
            // Thor 下屏：macOS 自己认三指、四指并跟手，这里再发一次会把刚打开的调度中心关掉
            if let self, self.platform != "macos", case let .dock(_, h, p, true) = f { self.swipe(horizontal: h, progress: p) }
        }
        if platform == "macos" { trackpad.tapMs = GestureParams.longPressMs; trackpad.twoTapMs = GestureParams.longPressMs }
        trackpad.onDragLockChange = { [weak self] on in
            self?.store.dragLocked = on
            if !on, self?.store.fingers.isEmpty == true { self?.fingersLifted() }
        }
        keys.sendKey = { [weak self] code, down, mods, rep in
            self?.session.input(["type": "input.key", "code": code, "down": down, "mods": mods, "rep": rep])
        }
        keys.sendText = { [weak self] s in self?.session.input(["type": "input.text", "s": s]) }
        keys.onModsChange = { [weak self] m in self?.store.mods = m }
        session.onState = { [weak self] s in self?.connChanged(s) }
        session.onMessage = { [weak self] m in self?.handleMessage(m) }
        session.onTouchBarFrame = { [weak self] d in self?.touchBarFrame(d) }
        session.onForget = { [weak self] _ in
            guard let self else { return }
            self.store.pairedHostName = nil
            self.store.host = nil
        }
    }

    /// 设置 hello.client.name（UIDevice 名）。DeckStore 目前没有公开入口，默认 "iPhone"/"Mac"。
    func setClientName(_ name: String) { session.client["name"] = name }

    // MARK: 指针

    static let swipeMin = 0.15
    /// 三指、四指滑动，方向同 Mac 触控板：上 = 调度中心，下 = 应用窗口，左右 = 换桌面
    static func swipeAction(horizontal: Bool, progress: Double) -> (Action, String)? {
        guard abs(progress) >= swipeMin else { return nil }
        if horizontal {
            return progress > 0 ? (.shortcut(keys: ["ctrl", "right"]), tr("Desktop on the right")) : (.shortcut(keys: ["ctrl", "left"]), tr("Desktop on the left"))
        }
        return progress > 0 ? (.system(op: "mission_control"), tr("Mission Control")) : (.system(op: "app_expose"), tr("App windows"))
    }
    private func swipe(horizontal: Bool, progress: Double) {
        guard let (a, label) = Self.swipeAction(horizontal: horizontal, progress: progress) else { return }
        invoke(a, key: "swipe", label: label)
    }

    private func sendPointer(_ m: PointerMsg) {
        // 指针租约被别的设备占着：不发（同网页版 blockPointer）
        if store.lease.byOther { return }
        var o = WireCodec.pointer(m)
        o["type"] = "input.pointer"
        session.input(o)
    }

    // MARK: 连接状态与消息

    private func connChanged(_ s: ConnState) {
        if s != .connected {
            // 断了：Host 已经替我们松开了，本地也丢掉按住状态，不补发抬起
            trackpad.reset()
            keys.dropAll()
            // 发出去还没被确认的文字：可能没到 Mac，退回输入框
            if let p = pendingText {
                pendingText = nil
                store.unsentText = p.text + (store.unsentText ?? "")
                showNotice(tr("Connection lost. The last text may not have reached the Mac; it is back in the text field"), error: true)
            }
            for (_, a) in pendingActions { a.timer.cancel() }
            pendingActions.removeAll()
            store.busy.removeAll()
            // 断线前的读数不留在屏上当成现在的
            store.clearMon()
            store.inputSource = nil
            waitingFocus = nil
        }
        if s == .unpaired {
            store.pairedHostName = nil
            rev = nil
        }
        store.conn = s
    }

    func handleMessage(_ m: [String: Any]) {
        guard let type = m["type"] as? String else { return }
        switch type {
        case "welcome":
            let h = m["host"] as? [String: Any] ?? [:]
            let name = h["name"] as? String ?? ""
            store.host = HostInfo(name: name, os: h["os"] as? String ?? "", version: h["version"] as? String ?? "")
            if let ax = WireCodec.bool(h["ax"]) { store.axGranted = ax }
            applyLease(m["lease"] as? [String: Any])
            if var c = deps.creds.load(), !name.isEmpty, c.hostName != name {
                c.hostName = name
                deps.creds.save(c)
            }
            if !name.isEmpty { store.pairedHostName = name }
            rev = nil
            if sysOn { session.raw(["type": "sys.subscribe", "on": true]) }
            if monOn { session.raw(["type": "mon.subscribe", "on": true]) }
            if languagePending { sendLanguage() }
            subscribeKbd()
            if tbOn { session.raw(["type": "touchbar.subscribe", "on": true]) }
        case "panel.snapshot":
            rev = WireCodec.int(m["rev"])
            applyPanel(m, keys: ["context", "strip", "deck", "apps"])
        case "panel.patch":
            guard let base = WireCodec.int(m["base_rev"]), let r = rev, base == r,
                  let set = m["set"] as? [String: Any] else {
                session.raw(["type": "panel.resync"])
                return
            }
            applyPanel(set, keys: Array(set.keys))
            rev = WireCodec.int(m["rev"]) ?? r
        case "lease":
            applyLease(m)
        case "pong":
            if let ts = WireCodec.num(m["ts"]) {
                let rtt = deps.nowMs() - ts
                if rtt >= 0 { store.rttMs = rtt }
                if let p = pendingText, ts >= p.pingTs { pendingText = nil }
            }
        case "action.result":
            actionResult(m)
        case "error":
            // 致命错误由 Session 处理（回配对页并带原因）；这里只管不断开连接的那几种
            if let code = m["code"] as? String, let t = Self.errorText[code] { showNotice(t, error: true) }
        case "sys":
            store.sys = WireCodec.sys(m)
        case "mon":
            guard monOn else { return }
            store.acceptMon(WireCodec.mon(m))
        case "kbd":
            let i = m["ime"] as? [String: Any]
            store.inputSource = (WireCodec.int(i?["count"]) ?? 0) < 2 ? nil : (i?["id"] as? String).map { id in
                let name = i?["name"] as? String ?? id
                return InputSourceInfo(id: id, name: name, short: i?["short"] as? String ?? String(name.prefix(4)))
            }
            if let e = WireCodec.bool(m["editing"]) { focusChanged(e) }
        case "pad":
            guard let d = WireCodec.bool(m["desktop"]) else { return }
            store.pad = PadInfo(desktop: d, byPosition: m["layout"] as? String == "position")
            if WireCodec.bool(m["refused"]) == true { showNotice(tr("PocketDeck has no Accessibility permission yet, so the gamepad cannot control the Mac"), error: true) }
        case "perf":
            store.perf = (m["mode"] as? String).flatMap(PerfMode.init(rawValue:))
            if WireCodec.bool(m["failed"]) == true { showNotice(tr("Could not change the performance mode"), error: true) }
        case "deck.page":
            guard m["page"] as? String == "keyboard" else { return }
            releaseAll()
            store.toggleKeyboardPage()
        case "deck.toggle":
            store.toggleDeck?()
        case "host.status":
            if let ax = WireCodec.bool(m["ax"]) { store.axGranted = ax }
        case "touchbar.status":
            guard tbOn else { return }
            let st = m["state"] as? String ?? ""
            store.touchBarState = st == "failed" ? "failed: \(m["error"] as? String ?? "unknown")" : st
        default:
            // pair.ok：Session 已存钥匙串
            break
        }
    }

    private func applyLease(_ o: [String: Any]?) {
        guard let o else { return }
        store.lease = Lease(held: WireCodec.bool(o["held"]) ?? false, byOther: WireCodec.bool(o["by_other"]) ?? false)
    }

    private func applyPanel(_ o: [String: Any], keys: [String]) {
        for k in keys {
            switch k {
            case "context": store.context = WireCodec.context(o["context"])
            case "strip": store.strip = WireCodec.items(o["strip"])
            case "deck": store.deck = WireCodec.deck(o["deck"])
            case "apps":
                let a = o["apps"] as? [String: Any] ?? [:]
                store.apps = Apps(favorites: (a["favorites"] as? [Any] ?? []).compactMap { app($0, runningList: false) },
                                  running: (a["running"] as? [Any] ?? []).compactMap { app($0, runningList: true) })
            default: break
            }
        }
    }

    /// 应用图标 data URL 按 bundle 只解码一次
    private func app(_ v: Any, runningList: Bool) -> AppEntry? {
        guard let o = v as? [String: Any], let b = o["bundle_id"] as? String else { return nil }
        var png = iconCache[b]
        if png == nil, let s = o["icon"] as? String, let d = WireCodec.dataURL(s) {
            iconCache[b] = d; png = d
        }
        return AppEntry(bundleID: b, name: o["name"] as? String ?? b, iconPNG: png,
                        running: runningList ? true : (WireCodec.bool(o["running"]) ?? false),
                        active: WireCodec.bool(o["active"]) ?? false, pid: WireCodec.int(o["pid"]))
    }

    var iconDecodeCount: Int { iconCache.count }

    // MARK: DeckStore 调用的方法（签名不许改）

    func handle(url: URL) {
        guard let link = PairLink(url: url) else {
            store.conn = .failed(reason: tr("Invalid QR code. Open the pairing window on the Mac again"))
            return
        }
        started = true
        keys.dropAll(); trackpad.reset()
        session.pair(link)
    }

    /// 换凭据重连。按住的键、手指先丢掉：旧连接断开时 Host 已经替我们松开。
    func adopt(_ c: Credentials) {
        started = true
        keys.dropAll(); trackpad.reset()
        store.pairedHostName = c.hostName ?? PairLink.hostName(of: c.host)
        session.adopt(c)
    }

    func setActive(_ active: Bool) {
        if active {
            if !started { started = true; session.start() } else { session.resume() }
        } else {
            trackpad.reset()
            keys.dropAll()
            session.suspend()
        }
    }

    func unpair() {
        trackpad.reset(); keys.dropAll()
        pendingText = nil; store.unsentText = nil
        session.forget(nil)
        store.host = nil; store.context = nil; store.strip = []; store.deck = nil
        store.apps = Apps(); store.sys = nil; store.rttMs = nil; store.lease = Lease()
        store.touchBarPNG = nil; store.touchBarState = nil
        iconCache.removeAll()
    }

    func retryNow() {
        started = true
        if session.state == .unpaired { session.start() } else { session.resume() }
    }

    func setScreen(w: Double, h: Double, scale: Double, maxTouch: Int) {
        session.screen = ["w": Int(w.rounded()), "h": Int(h.rounded()), "dpr": scale,
                          "orientation": w > h ? "landscape" : "portrait", "max_touch": maxTouch]
        trackpad.box = (w, h)
    }

    func setDragLock(_ on: Bool) { trackpad.setDragLock(on) }
    func pointerButton(right: Bool, down: Bool) { sendPointer(.button(right: right, down: down, fresh: false)) }
    func keyDown(_ name: String) { keys.keyDown(name) }
    func keyUp(_ name: String) { keys.keyUp(name) }
    func tapMod(_ m: Mod) { keys.tapMod(m) }
    func typeText(_ s: String) {
        guard !s.isEmpty else { return }
        guard store.conn == .connected, session.authed else {
            store.unsentText = (store.unsentText ?? "") + s
            showNotice(tr("Not connected to the Mac. The text was not sent; it is still in the text field"), error: true)
            return
        }
        keys.typeText(s)
        // 紧跟一个 ping：它的 pong 回来，说明前面的文字 Host 已经收到并处理了
        if let ts = session.probe() {
            pendingText = ((pendingText?.text ?? "") + s, ts)
        }
    }

    func invoke(_ a: Action, key: String = "", label: String = "") {
        let rid = Self.requestID()
        guard session.input(["type": "action.invoke", "request_id": rid, "action": WireCodec.action(a)]) else {
            showNotice(tr("Not connected to the Mac. “{0}” was not run", label), error: true)
            return
        }
        store.busy.insert(key)
        let t = deps.scheduler.after(Self.actionTimeout) { [weak self] in
            guard let self, let p = self.pendingActions.removeValue(forKey: rid) else { return }
            self.store.busy.remove(p.key)
        }
        pendingActions[rid] = (key, label, t)
    }

    private func actionResult(_ m: [String: Any]) {
        guard let rid = m["request_id"] as? String, let p = pendingActions.removeValue(forKey: rid) else { return }
        p.timer.cancel()
        store.busy.remove(p.key)
        if WireCodec.bool(m["ok"]) == false {
            showNotice(Self.actionFailText(m["error"] as? String, label: p.label), error: true)
        }
    }

    /// action.result 的 error → 给人看的一句话（出了什么事 + 怎么办）
    static func actionFailText(_ code: String?, label: String) -> String {
        let what = label.isEmpty ? tr("This action") : tr("“{0}”", label)
        switch code {
        case "forbidden": return tr("{0} was not run: this device was not given that permission. Revoke it on the Mac and pair again", what)
        case "not_installed": return tr("{0} was not run: the app is not installed on the Mac", what)
        case "not_running": return tr("{0} was not run: the app has quit", what)
        case "unknown_ref", "bad_action": return tr("{0} was not run: PocketDeck on the Mac does not know this button. Update both sides", what)
        default: return tr("{0} failed on the Mac. You can try again", what)
        }
    }

    /// 不断开连接的 error（§1、§5、§11）→ 给人看的一句话。lease_held 不弹：顶栏已经常驻「另一台设备在控制」。
    static var errorText: [String: String] { [
        "forbidden": tr("The Mac does not allow input from this device. Revoke it on the Mac and pair again"),
        "rate_limited": tr("Too fast: the Mac dropped some input. Wait a moment"),
        "too_long": tr("This text is too long and was not sent. Send it in parts"),
    ] }

    func showNotice(_ text: String, error: Bool) {
        store.notice = Notice(text: text, isError: error)
        noticeTimer?.cancel()
        noticeTimer = deps.scheduler.after(Self.noticeSeconds) { [weak self] in
            self?.store.notice = nil
            self?.noticeTimer = nil
        }
    }

    static func requestID() -> String {
        "r_" + (0..<12).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
    }

    func subscribeSys(_ on: Bool) {
        sysOn = on
        session.raw(["type": "sys.subscribe", "on": on])
    }

    // §14 键盘状态：连着就订，welcome 之后自动重订
    /// 手指还按着时来的焦点变化，抬起后再处理，只留最后一次
    private var waitingFocus: Bool?

    func subscribeKbd() {
        guard session.authed else { return }     // welcome 时 conn 还没变成 connected
        session.raw(["type": "kbd.subscribe", "on": true, "focus": store.followFocus])
        if !store.followFocus { waitingFocus = nil; store.returnPage = nil }
    }
    /// protocol §18. An older Host answers `unknown_type`, which is ignored.
    func sendLanguage() { languagePending = !session.input(["type": "lang.set", "lang": L10n.shared.language]) }
    /// Changed while offline: sent after the next welcome.
    private var languagePending = false
    func nextInputSource() { session.input(["type": "ime.next"]) }
    func setPad(_ f: [String: Any]) { session.input(f.merging(["type": "pad.set"]) { a, _ in a }) }

    func setPerf(_ m: PerfMode) {
        if !session.input(["type": "perf.set", "mode": m.rawValue]) { showNotice(tr("Not connected to the Mac. The performance mode was not changed"), error: true) }
    }

    /// 最后一根手指抬起
    func fingersLifted() { if let e = waitingFocus { waitingFocus = nil; focusChanged(e) } }

    private func focusChanged(_ editing: Bool) {
        guard store.followFocus else { return }
        // 按着手指、拖动锁着都不切
        guard store.fingers.isEmpty, !store.dragLocked else { waitingFocus = editing; return }
        waitingFocus = nil
        let to: Page
        if editing { guard store.page != .keyboard else { return }; to = .keyboard }
        else { guard store.page == .keyboard, let back = store.returnPage else { return }; to = back }
        releaseAll()
        store.returnPage = editing ? store.page : nil
        store.autoSwitching = true
        store.page = to
        store.autoSwitching = false
    }

    // §13 硬件监视
    private(set) var monOn = false
    private var volumeSent = -Double.infinity
    static let volumeEvery = 0.05

    func subscribeMon(_ on: Bool) {
        guard on != monOn else { return }
        monOn = on
        if !on { store.clearMon() }
        session.raw(["type": "mon.subscribe", "on": on])
    }

    func setVolume(_ level: Double, final: Bool) {
        let l = min(max(level, 0), 1), now = deps.uptime()
        store.mon?.volume?.level = l
        guard final || now - volumeSent >= Self.volumeEvery else { return }
        volumeSent = now
        session.input(["type": "volume.set", "level": (l * 1000).rounded() / 1000])
    }

    // §12 Touch Bar：订阅状态记在这里，welcome 之后自动重订（同 sysOn）
    private(set) var tbOn = false
    static let tbW = 2170.0, tbH = 60.0

    func subscribeTouchBar(_ on: Bool) {
        tbOn = on
        if !on { store.touchBarPNG = nil; store.touchBarState = nil }
        session.raw(["type": "touchbar.subscribe", "on": on])
    }

    func touchBar(x: Double, y: Double, down: Bool) {
        guard x.isFinite, y.isFinite else { return }
        let cx = min(max(x, 0), Self.tbW), cy = min(max(y, 0), Self.tbH)
        session.input(["type": "touchbar.touch", "x": cx, "y": cy, "down": down])
    }

    private func touchBarFrame(_ png: Data) {
        guard tbOn else { return }
        store.touchBarPNG = png
    }

    func releaseAll() {
        session.raw(["type": "input.release_all"])
        trackpad.reset()
        keys.dropAll()
        keys.resetMods()
    }
}
