// DeckStore：DeckUI 唯一要用的对象。状态只读给 UI，动作走方法。
// `DeckStore.demo()` 给预览和 UI 开发用，不连网，填假数据，动作只记到 `demoLog`。
import Foundation
import Observation

public enum ConnState: Equatable, Sendable {
    case unpaired                       // 钥匙串里没有配对信息，显示配对页
    case pairing                        // 已发 pair_code，等 Host 回 pending
    case awaitingApproval(deadline: Date) // Host 弹框了，等 Mac 上点允许（60 秒）
    case connecting
    case connected
    case reconnecting(attempt: Int)
    case failed(reason: String)         // 给人看的一句话（已经是中文）
}

public enum ModState: Equatable, Sendable { case off, once, lock }

/// 触控板给 UI 的反馈事件，只用来做动效，不影响发送。坐标是触控板视图内的点。
public enum TrackpadFeedback: Equatable, Sendable {
    case touchDown(id: Int, x: Double, y: Double)
    case touchUp(id: Int)
    case tap(x: Double, y: Double)
    case rightTap(x: Double, y: Double)
    case dragBegan, dragEnded
    case scroll(dx: Double, dy: Double, momentum: Bool)
    case scrollEnded
    case pinch(scale: Double)           // 从手势开始累计
    case rotate(radians: Double)        // 从手势开始累计
    case gestureEnded
    /// 三/四指横扫与上下扫。协议 v1 没有对应消息，本期只做反馈不发送。progress 为 -1…1。
    case dock(fingers: Int, horizontal: Bool, progress: Double, ended: Bool)
}

public enum Page: String, CaseIterable, Sendable { case trackpad, keyboard, panel, apps, system }

/// 一条短提示（几秒后自动消失）：动作失败、Mac 拒收、文字没送到等。text 已是给人看的中文。
public struct Notice: Equatable, Sendable {
    public var text: String
    public var isError: Bool
    public init(text: String, isError: Bool) { self.text = text; self.isError = isError }
}

public struct InputSourceInfo: Equatable, Sendable {
    public var id: String
    public var name: String
    /// 键帽上显示的短名：拼音、ABC
    public var short: String
}

/// §17 性能档：只管 CPU、GPU 频率和风扇
public enum PerfMode: String, CaseIterable, Sendable { case quiet, balanced, performance }

public struct PadInfo: Equatable, Sendable {
    /// true：手柄控制 Mac 的指针；false：手柄给游戏用
    public var desktop: Bool
    /// true：下方的键当 A（Xbox 位置）；false：印着 A 的键当 A
    public var byPosition: Bool
}

/// 设置页「手势」一节的一行：怎么做 → 等于什么
public struct HelpRow: Equatable, Sendable, Identifiable {
    public var id: String { how }
    public var how: String
    public var does: String
}

@MainActor
@Observable
public final class DeckStore {
    // MARK: 状态（UI 只读）
    public internal(set) var conn: ConnState = .unpaired
    public internal(set) var host: HostInfo? = nil
    public internal(set) var axGranted: Bool = true
    public internal(set) var lease = Lease()
    public internal(set) var context: AppContext? = nil
    public internal(set) var strip: [Item] = []
    public internal(set) var deck: Deck? = nil
    public internal(set) var apps = Apps()
    public internal(set) var sys: SysReading? = nil
    /// §13 硬件监视最新一条和最近 60 条。没订阅、Host 是老版本时为 nil / 空
    public internal(set) var mon: MonReading? = nil
    public internal(set) var monHistory: [MonReading] = []
    /// 最近一次 ping 往返毫秒，只在设置页显示。
    public internal(set) var rttMs: Double? = nil
    public internal(set) var mods: [Mod: ModState] = [:]
    /// 拖动锁定（触控板下方按钮）
    public internal(set) var dragLocked = false
    /// 已配对的 Mac 名（钥匙串里），没配对为 nil
    public internal(set) var pairedHostName: String? = nil
    /// §12 Touch Bar 最新一帧（PNG，2170×60）。没订阅或还没出帧为 nil。
    public internal(set) var touchBarPNG: Data? = nil
    /// §12 Touch Bar 状态：nil = 没订阅；"live" / "failed: <原因>"
    public internal(set) var touchBarState: String? = nil
    /// 短提示：动作没执行、Mac 拒收、刚发的文字可能没送到。几秒后自己变回 nil。
    public internal(set) var notice: Notice? = nil
    /// 已发出、还没等到 action.result 的动作。键是 Item.id；应用是 "app:<bundle_id>"。超时 5 秒自动清掉。
    public internal(set) var busy: Set<String> = []
    /// 没送到 Mac 的文字（离线时点了发送，或发送后连接断了、没等到 Host 确认）。输入框用 takeUnsentText() 取回。
    public internal(set) var unsentText: String? = nil

    public var page: Page = .trackpad { didSet { if !autoSwitching { returnPage = nil } } }
    /// 自动切到键盘页之前在哪一页；自己点过页签就作废
    @ObservationIgnored var returnPage: Page?
    @ObservationIgnored var autoSwitching = false
    /// 上屏点进文字框时自动切到键盘页，离开时切回。Thor 壳默认开（defaultFollowFocus），别处一直是关
    public var followFocus = UserDefaults.standard.object(forKey: "pd.followFocus") as? Bool ?? false {
        didSet { UserDefaults.standard.set(followFocus, forKey: "pd.followFocus"); impl?.subscribeKbd() }
    }
    /// 用户没动过这个设置时用的默认值，不存盘
    public func defaultFollowFocus(_ on: Bool) {
        guard UserDefaults.standard.object(forKey: "pd.followFocus") == nil else { return }
        followFocus = on
        UserDefaults.standard.removeObject(forKey: "pd.followFocus")
    }
    /// §14 当前输入法。Host 是老版本、或只有一种输入法时为 nil
    public internal(set) var inputSource: InputSourceInfo? = nil
    /// §16 Thor 手柄。没有手柄或 Host 是老版本时为 nil
    public internal(set) var pad: PadInfo? = nil
    public func setPad(desktop: Bool) { if isDemo { pad?.desktop = desktop; return }; impl?.setPad(["desktop": desktop]) }
    public func setPad(byPosition: Bool) { if isDemo { pad?.byPosition = byPosition; return }; impl?.setPad(["layout": byPosition ? "position" : "label"]) }
    /// §17 性能档。内核没有这个接口或 Host 是老版本时为 nil
    public internal(set) var perf: PerfMode? = nil
    public func setPerf(_ m: PerfMode) { if isDemo { perf = m; return }; impl?.setPerf(m) }
    /// 手柄 Y：打开键盘页，再按一次回去
    func toggleKeyboardPage() {
        if page == .keyboard { page = padReturn ?? .trackpad; padReturn = nil } else { padReturn = page; page = .keyboard }
    }
    @ObservationIgnored private var padReturn: Page?
    /// 系统页里打开了完整监视
    public var monitorOpen = false
    public var motion: MotionSettings = .load() { didSet { motion.save() } }
    /// 触控板灵敏度（加速曲线乘数），0.5…2，默认 1
    public var sensitivity: Double = UserDefaults.standard.object(forKey: "pd.sens") as? Double ?? 1 {
        didSet { UserDefaults.standard.set(sensitivity, forKey: "pd.sens") }
    }

    /// 动效反馈回调（触控板、按键）。UI 在 onAppear 里设置。
    @ObservationIgnored public var onTrackpad: (TrackpadFeedback) -> Void = { _ in }

    /// 本机壳用：请 Host 弹辅助功能授权。nil = 没有这个入口（iPhone）
    @ObservationIgnored public var requestAccess: (() -> Void)? = nil
    /// 本机壳用：Host 说收起或放出面板（§15）。别的客户端收不到这条消息
    @ObservationIgnored public var toggleDeck: (() -> Void)? = nil

    @ObservationIgnored let isDemo: Bool
    /// 屏上的数是编的，界面要标「演示」
    public var showsDemoData: Bool { isDemo }
    @ObservationIgnored public internal(set) var demoLog: [String] = []
    @ObservationIgnored var impl: DeckStoreImpl?

    public init(platform: String) {
        isDemo = false
        impl = DeckStoreImpl(store: self, platform: platform)
    }

    /// 本机壳用：凭据由外面给（Host 控制口 `pair.local`），只放内存，不碰钥匙串。
    /// 给 nil 就先停在 .unpaired，等 `adopt`。
    public convenience init(platform: String, credential: LocalCredential?) {
        self.init(platform: platform, credential: credential, deps: .live(creds: MemoryCredentialStore()))
    }

    init(platform: String, credential: LocalCredential?, deps: DeckDeps) {
        isDemo = false
        impl = DeckStoreImpl(store: self, platform: platform, deps: deps)
        if let credential { adopt(credential) }
    }

    /// 换成新领的凭据并立即重连
    public func adopt(_ c: LocalCredential) { impl?.adopt(c.stored) }

    init(demo: Void) { isDemo = true }

    // MARK: 生命周期
    /// 处理扫码进来的 pocketdeck://pair?... 链接
    public func handle(url: URL) { if isDemo { demoLog.append("url \(url)"); return }; impl?.handle(url: url) }
    /// scenePhase 变成 active / 离开 active
    public func setActive(_ active: Bool) { if isDemo { return }; impl?.setActive(active) }
    /// 忘记这台 Mac，回配对页
    public func unpair() { if isDemo { conn = .unpaired; return }; impl?.unpair() }
    public func retryNow() { impl?.retryNow() }
    /// 屏幕信息（hello.screen 用）。尺寸变化（转屏、开合）时再调一次。
    public func setScreen(w: Double, h: Double, scale: Double, maxTouch: Int) {
        if isDemo { return }; impl?.setScreen(w: w, h: h, scale: scale, maxTouch: maxTouch)
    }

    // MARK: 触控板（时间单位秒，用 CACurrentMediaTime / ProcessInfo.systemUptime）
    public func touchDown(id: Int, x: Double, y: Double, t: Double) { fingerDown("pad\(id)"); impl?.trackpad.down(id: id, x: x, y: y, t: t); onTrackpad(.touchDown(id: id, x: x, y: y)) }
    public func touchMove(id: Int, x: Double, y: Double, t: Double) { impl?.trackpad.move(id: id, x: x, y: y, t: t) }
    public func touchUp(id: Int, t: Double, cancelled: Bool) { impl?.trackpad.up(id: id, t: t, cancelled: cancelled); onTrackpad(.touchUp(id: id)); fingerUp("pad\(id)") }
    /// 每帧调用（显示链接），驱动惯性与延迟判定
    public func tick(t: Double) { impl?.trackpad.tick(t: t) }
    public func setDragLock(_ on: Bool) { if isDemo { dragLocked = on; return }; impl?.setDragLock(on) }
    /// 触控板下方的左键 / 右键：按下就发按下、抬起就发抬起（同网页版 pad.ts 下方按钮）
    public func pointerButton(right: Bool, down: Bool) {
        if isDemo { demoLog.append("button \(right ? "right" : "left") \(down)"); return }
        impl?.pointerButton(right: right, down: down)
    }
    /// hello.client.name，连上之前调（iOS 传 UIDevice.current.name）
    public func setClientName(_ name: String) { if isDemo { return }; impl?.setClientName(name) }

    // MARK: 手指（自动切页前要确认没有手指按着）
    @ObservationIgnored private(set) var fingers: Set<String> = []
    public func fingerDown(_ id: String) { fingers.insert(id) }
    public func fingerUp(_ id: String) { if fingers.remove(id) != nil, fingers.isEmpty { impl?.fingersLifted() } }

    /// UI language of this app. The Host follows it (menus, panel labels).
    public func setLanguage(_ code: String) { L10n.shared.set(code); if !isDemo { impl?.sendLanguage() } }

    /// 换下一个输入法
    public func nextInputSource() { if isDemo { demoLog.append("ime"); return }; impl?.nextInputSource() }
    /// 能上滑出符号的键：按下先等一下，抬起、按久了或按了别的键才发；上滑超过门槛改发 symbol
    public func flickDown(_ name: String, symbol: String) { if isDemo { demoLog.append("down \(name)"); return }; impl?.keys.flickDown(name, symbol: symbol) }
    /// 手指上滑过了门槛。返回 false：字已经发出去了，不改
    public func flickUp(_ name: String) -> Bool { if isDemo { demoLog.append("flick \(name)"); return true }; return impl?.keys.flick(name) ?? false }

    // MARK: 键盘（name 是 protocol/keycodes.json 的键名，或 "cmd"/"shift"/"opt"/"ctrl"/"fn"）
    public func keyDown(_ name: String) { if isDemo { demoLog.append("down \(name)"); return }; impl?.keyDown(name) }
    public func keyUp(_ name: String) { if isDemo { demoLog.append("up \(name)"); return }; impl?.keyUp(name) }
    /// 修饰键点按（once/lock/off 三态在 DeckCore 里算）
    public func tapMod(_ m: Mod) { if isDemo { mods[m] = (mods[m] ?? .off) == .off ? .once : .off; return }; impl?.tapMod(m) }
    /// 系统键盘打的字（含输入法上屏的整串）。没连上时不发，文字进 unsentText；发出后连接断了且 Host 没确认，也退回 unsentText。
    public func typeText(_ s: String) { if isDemo { demoLog.append("text \(s)"); return }; impl?.typeText(s) }
    /// 取回没送到的文字并清空（输入框把它放回去）
    public func takeUnsentText() -> String? { let t = unsentText; unsentText = nil; return t }

    // MARK: 动作
    public func invoke(_ item: Item) { if isDemo { demoLog.append("invoke \(item.id)"); return }; impl?.invoke(item.action, key: item.id, label: item.label) }
    public func launch(_ app: AppEntry) { if isDemo { demoLog.append("launch \(app.bundleID)"); return }; impl?.invoke(.launch(bundleID: app.bundleID), key: "app:" + app.bundleID, label: app.name) }

    // MARK: 帮助
    /// 触控板与键盘的隐藏操作，设置页「手势」一节照这张表列出来
    public static var gestureHelp: [HelpRow] { commonHelp + thorHelp }
    #if os(macOS)
    private static var thorHelp: [HelpRow] { [HelpRow(how: tr("Hold a key and flick up"), does: tr("Types the symbol at the top of the key"))] }
    #else
    private static let thorHelp: [HelpRow] = []
    #endif
    private static var commonHelp: [HelpRow] { [
        HelpRow(how: tr("Slide one finger"), does: tr("Move the pointer")),
        HelpRow(how: tr("Tap with one finger"), does: tr("Left click")),
        HelpRow(how: tr("Tap with two fingers"), does: tr("Right click")),
        HelpRow(how: tr("Slide two fingers"), does: tr("Scroll")),
        HelpRow(how: tr("Pinch / rotate two fingers"), does: tr("Zoom / rotate")),
        HelpRow(how: tr("Long-press then drag, or tap then hold and drag"), does: tr("Drag (left button held)")),
        HelpRow(how: tr("Drag lock"), does: tr("Keeps the left button down; tap the trackpad to release")),
        HelpRow(how: tr("Tap a modifier key"), does: tr("Applies to the next key only")),
        HelpRow(how: tr("Double-tap a modifier key"), does: tr("Locks it; tap again or change page to unlock")),
    ] }
    /// 手柄控制 Mac 时各键的作用
    public static var padHelp: [HelpRow] { [
        HelpRow(how: tr("Left stick / right stick"), does: tr("Move the pointer / scroll")),
        HelpRow(how: "A / X", does: tr("Left click (hold to drag) / right click")),
        HelpRow(how: "B", does: tr("Back; Esc in apps without Back")),
        HelpRow(how: "Y", does: tr("Open or close the keyboard page")),
        HelpRow(how: tr("D-pad"), does: tr("Arrow keys")),
        HelpRow(how: "L1 / R1", does: tr("Esc / Return")),
        HelpRow(how: tr("Hold L2 / R2"), does: tr("Slower / faster pointer")),
        HelpRow(how: "START / SELECT", does: tr("Mission Control / app overview")),
        HelpRow(how: tr("Hold BACK, or SELECT and START together"), does: tr("Switch between the game and controlling the Mac")),
    ] }
    public func subscribeSys(_ on: Bool) { if isDemo { return }; impl?.subscribeSys(on) }

    /// §13：系统页出现时订阅，离开就退订（Host 没人订阅时完全不采样）
    public func subscribeMon(_ on: Bool) { if isDemo { return }; impl?.subscribeMon(on) }
    /// 设音量 0…1（拖动时可以连着调，这里限到每 50 ms 一条，松手那次 final 必发）
    public func setVolume(_ level: Double, final: Bool) {
        if isDemo { demoLog.append(String(format: "volume %.2f %@", level, final ? "end" : "drag")); mon?.volume?.level = level; return }
        impl?.setVolume(level, final: final)
    }

    // MARK: Touch Bar（§12）
    /// 显示 Touch Bar 条的视图出现时 on:true，消失时 on:false。断线重连后 DeckCore 自己重订。
    public func subscribeTouchBar(_ on: Bool) { if isDemo { return }; impl?.subscribeTouchBar(on) }
    /// x/y 是画面像素坐标（0…2170, 0…60）。按下、滑动中都发 down:true，抬起发 down:false。
    public func touchBar(x: Double, y: Double, down: Bool) {
        if isDemo { demoLog.append("tb \(Int(x)),\(Int(y)) \(down)"); return }
        impl?.touchBar(x: x, y: y, down: down)
    }
    /// 切页、进后台前调用：发 input.release_all，复位手势与修饰键
    public func releaseAll() { if isDemo { return }; impl?.releaseAll() }
}

/// 动效设置（档位 + 可调参数），存 UserDefaults。TuningPanel 直接改它。
/// 数值照 duo-app：页签/面板/出现消失 `.bouncy(duration: 0.38–0.45)`，键帽按下 0.96 + `.snappy(0.12)`，触感 soft 0.5。
public struct MotionSettings: Codable, Equatable, Sendable {
    public enum Tier: String, Codable, CaseIterable, Sendable { case off, calm, bold, wild }
    public var tier: Tier = .bold
    /// 页签、面板、出现消失的动画时长（秒）
    public var springResponse: Double = 0.4
    /// 按键按下缩放
    public var keyPressScale: Double = 0.96
    /// 触感强度 0…1
    public var haptics: Double = 0.5
    /// 划痕（Windows 式触摸动效）：触控板和 Touch Bar 上手指划过留一条会淡掉的尾巴
    /// 尾巴保留多久（秒），0 = 不画
    public var trailLife: Double = 0.35
    /// 头部粗细（pt），尾巴往后逐渐变细
    public var trailWidth: Double = 18
    /// 头部不透明度 0…1
    public var trailAlpha: Double = 0.32

    public init() {}

    enum CodingKeys: String, CodingKey { case tier, springResponse, keyPressScale, haptics, trailLife, trailWidth, trailAlpha }
    /// 新加的字段缺省取默认值：已存的 v2 设置照样能读（只有四个旧字段）
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let z = MotionSettings()
        tier = try c.decodeIfPresent(Tier.self, forKey: .tier) ?? z.tier
        springResponse = try c.decodeIfPresent(Double.self, forKey: .springResponse) ?? z.springResponse
        keyPressScale = try c.decodeIfPresent(Double.self, forKey: .keyPressScale) ?? z.keyPressScale
        haptics = try c.decodeIfPresent(Double.self, forKey: .haptics) ?? z.haptics
        trailLife = try c.decodeIfPresent(Double.self, forKey: .trailLife) ?? z.trailLife
        trailWidth = try c.decodeIfPresent(Double.self, forKey: .trailWidth) ?? z.trailWidth
        trailAlpha = try c.decodeIfPresent(Double.self, forKey: .trailAlpha) ?? z.trailAlpha
    }

    public static func preset(_ t: Tier) -> MotionSettings {
        var m = MotionSettings(); m.tier = t
        switch t {
        case .off: m.springResponse = 0; m.keyPressScale = 1; m.haptics = 0.5; m.trailLife = 0
        case .calm: m.springResponse = 0.3; m.keyPressScale = 0.98; m.trailLife = 0.22; m.trailAlpha = 0.22
        case .bold: break
        case .wild: m.springResponse = 0.45; m.keyPressScale = 0.93; m.haptics = 0.8; m.trailLife = 0.6; m.trailWidth = 24; m.trailAlpha = 0.45
        }
        return m
    }

    static let key = "pd.motion.v2"   // v1 存的是 S1 自编动效的参数，换 key 丢掉
    public static func load() -> MotionSettings {
        guard let d = UserDefaults.standard.data(forKey: key),
              let m = try? JSONDecoder().decode(MotionSettings.self, from: d) else { return MotionSettings() }
        return m
    }
    /// 用户改过动效设置（没改过时各个壳可以有自己的默认档）
    public static var hasSaved: Bool { UserDefaults.standard.data(forKey: key) != nil }
    public func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) }
    }
}
