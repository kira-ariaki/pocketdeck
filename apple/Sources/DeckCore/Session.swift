// WebSocket 连接、hello、配对、重连、ping、seq/ts（protocol.md §3、§4、§10）。
// 传输层抽象成 WSTransport：真实现是 URLSessionWebSocketTask + 指纹校验，单测换成假的。
import Foundation

/// 一条 WebSocket 连接。所有回调在主线程。onClose 只回调一次（code 为 WebSocket 关闭码，网络错误为 nil）。
/// onData 收二进制帧：`TBF1` 开头的是 Touch Bar 画面（§12），其余由 Session 当 UTF-8 文本处理（旧行为）。
@MainActor
protocol WSTransport: AnyObject {
    var onOpen: (() -> Void)? { get set }
    var onText: ((String) -> Void)? { get set }
    var onData: ((Data) -> Void)? { get set }
    var onClose: ((Int?) -> Void)? { get set }
    func connect()
    func send(_ text: String)
    func close()
}

/// URLSessionWebSocketTask 实现。升级请求不带 Origin（§1.1 非浏览器客户端）。
@MainActor
final class URLSessionTransport: WSTransport {
    var onOpen: (() -> Void)?
    var onText: ((String) -> Void)?
    var onData: ((Data) -> Void)?
    var onClose: ((Int?) -> Void)?

    private let url: URL
    private let delegate: PinningDelegate
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var closed = false

    /// hostPort："ip:port"；fp：根证书指纹，nil 走系统信任
    init(hostPort: String, fp: String?) {
        url = URL(string: "wss://\(hostPort)/ws")!
        delegate = PinningDelegate(fp: fp, host: PairLink.hostName(of: hostPort))
    }

    func connect() {
        let q = OperationQueue.main
        delegate.onOpen = { [weak self] in Self.onMain { self?.onOpen?() } }
        delegate.onClose = { [weak self] code in Self.onMain { self?.finish(code) } }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.waitsForConnectivity = false
        let s = URLSession(configuration: cfg, delegate: delegate, delegateQueue: q)
        session = s
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        let t = s.webSocketTask(with: req)
        t.maximumMessageSize = 1 << 20
        task = t
        t.resume()
        receive()
    }

    private nonisolated static func onMain(_ f: @escaping @MainActor () -> Void) {
        if Thread.isMainThread { MainActor.assumeIsolated { f() } }
        else { DispatchQueue.main.async { MainActor.assumeIsolated { f() } } }
    }

    private func receive() {
        task?.receive { [weak self] r in
            Self.onMain {
                guard let self, !self.closed else { return }
                switch r {
                case .success(.string(let s)): self.onText?(s); self.receive()
                case .success(.data(let d)): self.onData?(d); self.receive()
                case .success: self.receive()
                case .failure:
                    let c = self.task?.closeCode.rawValue ?? 0
                    self.finish(c == 0 ? nil : c)
                }
            }
        }
    }

    private func finish(_ code: Int?) {
        guard !closed else { return }
        closed = true
        task?.cancel()
        session?.invalidateAndCancel()
        let cb = onClose
        onOpen = nil; onText = nil; onData = nil; onClose = nil
        cb?(code)
    }

    func send(_ text: String) {
        guard !closed else { return }
        inFlight += 1
        task?.send(.string(text)) { [weak self] _ in
            Self.onMain { guard let self else { return }; self.inFlight -= 1; if self.inFlight == 0 { self.drained?() } }
        }
    }

    private var inFlight = 0
    private var drained: (() -> Void)?

    /// 主动关闭：不回调 onClose。还有没写完的帧（如进后台前的 release_all）先等写完，最多 0.5 秒。
    func close() {
        guard !closed else { return }
        closed = true
        onOpen = nil; onText = nil; onData = nil; onClose = nil
        let t = task, s = session
        let finish = { t?.cancel(with: .normalClosure, reason: nil); s?.invalidateAndCancel() }
        if inFlight == 0 { finish(); return }
        var done = false
        let once = { if !done { done = true; finish() } }
        drained = once
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { once() }
    }
}

/// 会话：一条连接的生命周期 + 重连。把收到的消息转成 SessionEvent 交给 DeckStoreImpl。
@MainActor
final class Session {
    static let backoff: [Double] = [0.5, 1, 2, 4, 8]
    static let pingEvery = 2.0
    /// 发出 ping 后这么多秒没等到它（或更晚的）pong，就当连接已死：Wi-Fi 静默掉线、Mac 睡眠或卡住时没有 FIN。
    /// 最坏 2 + 3 = 5 秒看出来，早于 Host 那边 6 秒踢掉会话（§10）。
    static let pongTimeout = 3.0
    static let fatalCodes: Set<String> = ["auth_failed", "revoked", "pair_denied", "pair_code_invalid", "pair_timeout", "need_pair"]

    struct Target: Equatable { var host: String; var fp: String? }

    let creds: CredentialStore
    let scheduler: Scheduler
    let nowMs: () -> Double
    let makeTransport: (Target) -> WSTransport

    var client: [String: Any] = ["name": "iPhone", "platform": "ios", "ua": "PocketDeck/0.2"]
    var screen: [String: Any] = ["w": 0, "h": 0, "dpr": 1, "orientation": "portrait", "max_touch": 5]

    // 回调（DeckStoreImpl 设置）
    var onState: (ConnState) -> Void = { _ in }
    var onMessage: ([String: Any]) -> Void = { _ in }
    /// §12 Touch Bar 画面（去掉 TBF1 头的 PNG）
    var onTouchBarFrame: (Data) -> Void = { _ in }
    static let touchBarMagic = Data("TBF1".utf8)
    /// 致命错误清掉钥匙串后回调（code）
    var onForget: (String) -> Void = { _ in }

    private(set) var authed = false
    private(set) var state: ConnState = .unpaired
    private var ws: WSTransport?
    private var seq = 0
    private var attempt = 0
    private var retryTimer: Cancellable?
    private var pingTimer: Cancellable?
    /// 等 pong 的超时定时器，和启动它的那个 ping 的 ts
    private var pongTimer: Cancellable?
    private var pongWaitTs = 0.0
    /// 最近一次 ping 的 ts（毫秒）。每次严格递增，pong 回显它，用来判断「这条 ping 之前发的东西 Host 都处理过了」。
    private var lastPingTs = 0.0
    /// 扫码进来、还没发出去的配对链接
    private(set) var pairLink: PairLink?
    /// 本条连接走的是配对（hello 带 pair_code）
    private var usingPair: Target?
    private var stopped = false

    init(creds: CredentialStore, scheduler: Scheduler, nowMs: @escaping () -> Double,
         makeTransport: @escaping (Target) -> WSTransport) {
        self.creds = creds; self.scheduler = scheduler; self.nowMs = nowMs; self.makeTransport = makeTransport
    }

    private func setState(_ s: ConnState) { state = s; onState(s) }

    // MARK: 控制

    /// 有钥匙串或待用的配对码就连
    func start() {
        stopped = false
        if creds.load() != nil || pairLink != nil { open() } else { setState(.unpaired) }
    }

    /// 扫码：新配对优先于已存的钥匙串
    func pair(_ link: PairLink) {
        stopped = false
        pairLink = link
        attempt = 0
        open()
    }

    /// 换一份现成的凭据立即连（Thor 壳从 Host 控制口领的），旧连接丢掉
    func adopt(_ c: Credentials) {
        creds.save(c)
        pairLink = nil
        stopped = false
        attempt = 0
        open()
    }

    /// 忘记这台 Mac（unpair 或致命错误）。致命错误回到配对页时带上原因和下一步怎么做。
    func forget(_ why: String?) {
        creds.clear()
        pairLink = nil
        stopped = true
        teardown()
        if let why {
            onForget(why)
            setState(.failed(reason: Self.forgetReason(why)))
        } else {
            setState(.unpaired)
        }
    }

    static var repairHint: String { tr("On the Mac, choose PocketDeck › Pair New Device… in the menu bar, then scan the code with the iPhone camera.") }

    /// 致命错误码 → 配对页上给人看的原因（出了什么事 + 下一步）
    static func forgetReason(_ code: String) -> String {
        switch code {
        case "pair_denied": return tr("Pairing was denied on the Mac. ") + repairHint
        case "pair_code_invalid": return tr("This pairing code was used or has expired. ") + repairHint
        case "pair_timeout": return tr("Nobody clicked Allow on the Mac within 60 seconds. ") + repairHint
        case "revoked": return tr("This device was removed on the Mac. ") + repairHint
        case "auth_failed", "need_pair": return tr("This Mac no longer recognizes this device. ") + repairHint
        default: return tr("The pairing with the Mac is no longer valid. ") + repairHint
        }
    }

    /// 进后台：先发 release_all 再断
    func suspend() {
        if authed { raw(["type": "input.release_all"]) }
        let wasPairing = usingPair != nil
        stopped = true
        teardown()
        if creds.load() != nil { setState(.reconnecting(attempt: 0)) }
        else if pairLink != nil { setState(.pairing) }          // 码还没发出去，回前台接着用
        else if wasPairing { setState(.failed(reason: tr("Pairing was interrupted. Open the pairing window on the Mac again"))) }
        else { setState(.unpaired) }
    }

    /// 回前台 / 手动重试：立即连，不等退避
    func resume() {
        stopped = false
        attempt = 0
        if ws != nil { return }                 // 已连上或正在连：别打断（扫码和回前台常常同时到）
        if creds.load() != nil || pairLink != nil { open() }
    }

    private func teardown() {
        retryTimer?.cancel(); retryTimer = nil
        pingTimer?.cancel(); pingTimer = nil
        pongTimer?.cancel(); pongTimer = nil
        let w = ws
        ws = nil
        authed = false
        usingPair = nil
        w?.close()
    }

    private func open() {
        teardown()
        let stored = creds.load()
        let target: Target
        if let l = pairLink { target = Target(host: l.host, fp: l.fp) }
        else if let c = stored { target = Target(host: c.host, fp: c.fp) }
        else { setState(.unpaired); return }
        let isPair = pairLink != nil
        setState(isPair ? .pairing : (attempt > 0 ? .reconnecting(attempt: attempt) : .connecting))
        let w = makeTransport(target)
        ws = w
        seq = 0
        var fatal = false
        w.onOpen = { [weak self, weak w] in
            guard let self, let w, self.ws === w else { return }
            var hello: [String: Any] = ["type": "hello", "proto": 1, "client": self.client, "screen": self.screen]
            if let l = self.pairLink {
                hello["pair_code"] = l.code
                self.usingPair = target
                self.pairLink = nil          // 码只能用一次，发出去就丢掉
            } else if let c = self.creds.load() {
                hello["device_id"] = c.deviceID
                hello["token"] = c.token
            }
            if let s = WireCodec.encode(hello) { w.send(s) }
        }
        let textHandler: (String) -> Void = { [weak self, weak w] text in
            guard let self, let w, self.ws === w, let m = WireCodec.decode(text), let type = m["type"] as? String else { return }
            switch type {
            case "pair.pending":
                // Mac 上弹框了，60 秒内要点允许（§4）
                self.setState(.awaitingApproval(deadline: Date(timeIntervalSince1970: self.nowMs() / 1000 + 60)))
            case "pair.ok":
                if let d = m["device_id"] as? String, let t = m["token"] as? String, let tg = self.usingPair {
                    self.creds.save(Credentials(host: tg.host, fp: tg.fp, deviceID: d, token: t, hostName: nil))
                }
            case "welcome":
                self.authed = true
                self.attempt = 0
                self.usingPair = nil
                self.startPing()
            case "pong":
                if let ts = WireCodec.num(m["ts"]), ts >= self.pongWaitTs { self.pongTimer?.cancel(); self.pongTimer = nil }
            case "error":
                if let code = m["code"] as? String, Self.fatalCodes.contains(code) {
                    fatal = true
                    self.onMessage(m)
                    self.forget(code)
                    return
                }
            default: break
            }
            self.onMessage(m)
            if type == "welcome" { self.setState(.connected) }
        }
        w.onText = textHandler
        // §12：TBF1 开头的二进制帧是 Touch Bar 画面（只在已鉴权时收），其余二进制照旧当 UTF-8 文本
        w.onData = { [weak self, weak w] d in
            guard let self, let w, self.ws === w else { return }
            if d.count >= 4, d.prefix(4) == Self.touchBarMagic {
                if self.authed { self.onTouchBarFrame(Data(d.dropFirst(4))) }
                return
            }
            if let s = String(data: d, encoding: .utf8) { textHandler(s) }
        }
        w.onClose = { [weak self, weak w] code in
            guard let self, let w, self.ws === w else { return }
            let wasPair = self.usingPair != nil
            self.ws = nil
            self.authed = false
            self.usingPair = nil
            self.pingTimer?.cancel(); self.pingTimer = nil
            self.pongTimer?.cancel(); self.pongTimer = nil
            if fatal || self.stopped { return }
            // 4003/4008 但没收到 error（不该发生）：当作鉴权失败
            if code == 4003 || code == 4008 { self.forget(code == 4008 ? "pair_timeout" : "auth_failed"); return }
            if code == 4001 { self.stopped = true; self.setState(.failed(reason: Self.protoReason)); return }
            if self.creds.load() == nil && self.pairLink == nil {
                // 配对码已经发出去（Host 那边已作废）却没拿到结果
                self.setState(wasPair ? .failed(reason: tr("Pairing was interrupted. Scan the code again")) : .unpaired)
                return
            }
            self.scheduleRetry()
        }
        w.connect()
    }

    static var protoReason: String { tr("The PocketDeck versions do not match. Update PocketDeck on both the iPhone and the Mac") }

    private func scheduleRetry() {
        retryTimer?.cancel()
        let d = Self.backoff[min(attempt, Self.backoff.count - 1)]
        attempt += 1
        setState(.reconnecting(attempt: attempt))
        retryTimer = scheduler.after(d) { [weak self] in self?.open() }
    }

    private func startPing() {
        pingTimer?.cancel()
        let tick: @MainActor () -> Void = { [weak self] in self?.pingLoop() }
        tick()
    }

    private func pingLoop() {
        guard authed else { return }
        probe()
        pingTimer = scheduler.after(Self.pingEvery) { [weak self] in self?.pingLoop() }
    }

    /// 发一个 ping，返回它的 ts（严格递增）。没鉴权时不发，返回 nil。
    /// pong 按顺序回来：收到 ts ≥ 这个值的 pong，说明在它之前发出的消息 Host 都已经处理了。
    @discardableResult
    func probe() -> Double? {
        guard authed else { return nil }
        let ts = max(nowMs().rounded(), lastPingTs + 1)
        lastPingTs = ts
        // 先上定时器再发：测试里的假传输会在 send 里同步回 pong
        if pongTimer == nil {
            pongWaitTs = ts
            pongTimer = scheduler.after(Self.pongTimeout) { [weak self] in self?.connectionLost() }
        }
        guard raw(["type": "ping", "ts": ts]) else { return nil }
        return ts
    }

    /// pong 超时：连接没断但已经不通。主动关掉，按普通断线走重连。
    private func connectionLost() {
        pongTimer = nil
        guard let w = ws, authed else { return }
        let cb = w.onClose
        w.close()
        cb?(nil)
    }

    // MARK: 发送

    @discardableResult
    func raw(_ o: [String: Any]) -> Bool {
        guard let ws, authed, let s = WireCodec.encode(o) else { return false }
        ws.send(s)
        return true
    }

    /// 输入与动作：带本连接递增的 seq 与毫秒 ts
    @discardableResult
    func input(_ o: [String: Any]) -> Bool {
        guard ws != nil, authed else { return false }
        var m = o
        seq += 1
        m["seq"] = seq
        m["ts"] = nowMs().rounded()
        return raw(m)
    }

    var isAwaitingAuth: Bool { ws != nil && !authed }
}
