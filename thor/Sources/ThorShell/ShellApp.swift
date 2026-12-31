import AppKit
import DeckCore
import DeckUI

public struct ShellConfig {
    /// Host 的数据目录，控制口在里面（PD_DATA_DIR，跟 Host 用同一个变量）
    public var dataDir: String
    /// PD_SCREEN：盖哪块屏（UUID、ID 或名字）
    public var screen: String?
    /// PD_WINDOW=1：在主屏开 620×540 点的开发窗口
    public var window: Bool

    public init(_ env: [String: String] = ProcessInfo.processInfo.environment) {
        dataDir = env["PD_DATA_DIR"] ?? NSHomeDirectory() + "/Library/Application Support/PocketDeck"
        screen = env["PD_SCREEN"].flatMap { $0.isEmpty ? nil : $0 }
        window = env["PD_WINDOW"] == "1"
    }
    var socket: String { dataDir + "/control.sock" }
    /// 给体检命令看的当前状态，只在变化时写
    var stateFile: String { dataDir + "/thor-state.json" }
    var logFile: String { dataDir + "/thor.log" }
}

/// 壳：选屏、贴合、领凭据。窗口没有合适的屏时不开，连接照常保持。
@MainActor
public final class ShellApp: NSObject, NSApplicationDelegate {
    private let config: ShellConfig
    private let store: DeckStore
    private let nav = ThorRoot.Nav()
    private let linker: LocalLinker
    private var panel: DeckPanel?
    private var fitted: (CGRect, CGFloat)?
    private var lockFD: Int32 = -1
    private var stateTimer: Timer?
    private var lastState: Data?
    /// AYN 键长按收起了面板（§15）。不存盘，壳重启后总是显示
    private var hidden = false

    public init(config: ShellConfig) {
        self.config = config
        store = DeckStore(platform: "macos", credential: nil)
        store.setClientName("Thor bottom screen")
        if !MotionSettings.hasSaved { store.motion = .preset(.calm) }
        store.defaultFollowFocus(true)
        linker = LocalLinker(store: store, socket: config.socket, name: "Thor bottom screen")
        super.init()
        let sock = config.socket
        store.toggleDeck = { [weak self] in self?.toggleDeck() }
        store.requestAccess = { LocalControl.send(["cmd": "ax.request"], socket: sock) }
    }

    public func applicationDidFinishLaunching(_ n: Notification) {
        // 壳可能比 Host 先起，目录还没有
        try? FileManager.default.createDirectory(atPath: config.dataDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard takeLock() else {
            Self.log("another shell is already connected to \(config.dataDir), exiting")
            exit(1)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        Self.openLog(config.logFile)
        Self.log("started pid=\(getpid())")
        refit()
        linker.start()
        watchConn()
        writeState()
        stateTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.writeState() }
        }
    }

    public func applicationWillTerminate(_ n: Notification) { linker.stop(); store.setActive(false) }

    @objc private func screensChanged() { refit() }

    private func refit() {
        let all = ScreenPick.current()
        let target: (frame: CGRect, scale: CGFloat)?
        if config.window {
            target = all.first(where: \.main).map { s in
                let c = ThorMetrics.canvas
                return (CGRect(x: (s.frame.midX - c.width / 2).rounded(), y: (s.frame.midY - c.height / 2).rounded(),
                               width: c.width, height: c.height), s.scale)
            }
        } else {
            target = ScreenPick.pick(all, want: config.screen).map { ($0.frame, $0.scale) }
        }
        guard let t = target else {
            if panel != nil || fitted == nil { Self.log("no usable bottom screen; waiting for a display change. Present: \(all.map { "\($0.name) id=\($0.id) \($0.uuid) main=\($0.main)" })") }
            store.releaseAll()
            panel?.orderOut(nil); panel = nil
            fitted = (.null, 0)
            return
        }
        if let f = fitted, f.0 == t.frame, f.1 == t.scale, panel != nil { return }
        fitted = (t.frame, t.scale)
        let p = panel ?? DeckPanel(dev: config.window)
        panel = p
        p.fit(t.frame, store: store, nav: nav)
        store.setScreen(w: ThorMetrics.canvas.width, h: ThorMetrics.canvas.height, scale: p.backingScaleFactor, maxTouch: 10)
        if !hidden { p.orderFrontRegardless() }
        excludePointer()
        Self.log("window \(t.frame), zoom \(p.zoom), screen scale \(t.scale)")
    }

    /// 收起时下屏露出桌面，指针也放行；放出来时不激活本程序，上屏的焦点不变
    private func toggleDeck() {
        guard let p = panel else { return }
        hidden.toggle()
        if hidden {
            store.releaseAll()
            p.orderOut(nil)
            if !config.window { LocalControl.send(["cmd": "pointer.exclude", "display": NSNull()], socket: config.socket) }
        } else {
            p.orderFrontRegardless()
            excludePointer()
        }
        Self.log(hidden ? "panel hidden" : "panel shown")
        writeState()
    }

    /// 连接状态变化写一行日志，排障用
    private func watchConn() {
        withObservationTracking { _ = store.conn } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self else { return }
                Self.log("connection: \(self.store.conn)")
                self.watchConn()
                if self.store.conn == .connected { self.excludePointer() }
                self.writeState()
            } }
        }
    }

    /// 告诉 Host 指针别进壳盖着的那块屏。Host 只记在内存里，所以每次连上、每次换屏都发。
    private func excludePointer() {
        guard !config.window, !hidden, panel != nil, let s = ScreenPick.pick(ScreenPick.current(), want: config.screen) else { return }
        LocalControl.send(["cmd": "pointer.exclude", "display": s.uuid.isEmpty ? String(s.id) : s.uuid], socket: config.socket)
    }

    private func writeState() {
        let o = ShellState.json(conn: store.conn, ax: store.axGranted, panel: panel?.isVisible == true ? panel?.frame : nil,
                                screens: ScreenPick.current(), hidden: hidden && panel != nil)
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes]), d != lastState else { return }
        let tmp = config.stateFile + ".tmp"
        try? FileManager.default.removeItem(atPath: tmp)
        guard FileManager.default.createFile(atPath: tmp, contents: d, attributes: [.posixPermissions: 0o600]),
              rename(tmp, config.stateFile) == 0 else { return }
        lastState = d
    }

    /// 同一个 Host 只许一个壳：两个壳会互相作废对方的凭据
    private func takeLock() -> Bool {
        let name = "pocketdeck-thor" + config.dataDir.replacingOccurrences(of: "/", with: "_") + ".lock"
        lockFD = open(NSTemporaryDirectory() + name, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        return lockFD >= 0 && flock(lockFD, LOCK_EX | LOCK_NB) == 0
    }

    private static var logHandle: FileHandle?

    /// launchd 起的进程没有终端，日志另存一份。超过 256 KB 就从头写
    static func openLog(_ path: String) {
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? nil
        if size.map({ $0 > 256 << 10 }) ?? true {
            FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        logHandle = FileHandle(forWritingAtPath: path)
        _ = try? logHandle?.seekToEnd()
    }

    static func log(_ s: String) {
        FileHandle.standardError.write(Data("thor: \(s)\n".utf8))
        try? logHandle?.write(contentsOf: Data("\(Date().formatted(.iso8601)) \(s)\n".utf8))
    }
}
