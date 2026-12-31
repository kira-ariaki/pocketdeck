import Foundation
import Security
import ApplicationServices
import AppKit

/// Host 总控：持有配置、证书、两个监听端口。各子系统在其他文件里以 extension 补充。
public final class PDHost: WebServerDelegate {
    public let config: Config
    public internal(set) var lan: Bool = false
    var tls: TLSMaterial?
    var certs: CertManager
    var mainServer: WebServer?
    var certServer: WebServer?

    // 会话与配对（§3–§4）
    public internal(set) var devices: DeviceStore!
    public internal(set) var settings: SettingsStore!
    var sessions: [Int: Session] = [:]
    var pairCode: PairCode?
    public internal(set) var pending: [PendingPair] = []
    var authFails = AuthFailTracker()
    var dedup = DedupCache()
    public internal(set) var axTrusted = false
    var control: ControlServer?
    var timers: [DispatchSourceTimer] = []
    /// 重签失败时下一次再试的时间（单调秒）
    var certRetryAt = 0.0
    /// UI 层订阅 Host 状态变化（在 pdQueue 上回调）。
    public var observers: [(HostEvent) -> Void] = []

    // 输入（§5）
    public internal(set) var injectorMode: String = "post"
    var injector: Injector = RecordInjector()
    let postInjector = PostInjector()
    /// 指针不许进的显示器（UUID 或 ID），见 PointerFence.swift
    public internal(set) var pointerExclude: String?
    let recordInjector: Injector = RecordInjector()
    public internal(set) var eventLog = EventLog(capacity: 5000)
    var states: [String: DeviceInputState] = [:]
    public internal(set) var leaseHolder: String?
    var leaseLastActivity: Double = 0
    var clickTracker = ClickTracker()

    // 面板、上下文、系统读数（§8、§10）
    var panels = PanelLibrary()
    var keymap: Keymap?
    var context: (bundleId: String, name: String) = ("", "")
    public internal(set) var panelRev = 0
    var currentPanel: Panel?
    var appsCache: JSONObject = ["favorites": [JSONObject](), "running": [JSONObject]()]
    var sysMonitor = SysMonitor()
    var lastSys: JSONObject?
    let appCatalog = AppCatalog()

    // Touch Bar（§12）
    let tb = TouchBarState()

    // 硬件监视（§13）
    let monitor = MonitorHub()

    // 键盘状态（§14）
    let keyboardWatch = KeyboardWatch()
    var kbdInput: InputSource?
    var kbdInputs = 0
    var kbdEditing: Bool?

    // AYN 键（§15）
    let ayn = AynKey()

    // 手柄（§16）
    let pad = PadLink()
    let perf = PerfLink()

    func notify(_ e: HostEvent) { for o in observers { o(e) } }

    public init(config: Config) {
        self.config = config
        self.certs = CertManager(dir: config.tlsDir, wideCA: config.noRTC)
    }

    /// 在 pdQueue 上调用。
    public func start() throws {
        config.ensureDirs()
        Log.shared.open(at: config.logFile)
        log("PocketDeck \(pocketDeckVersion) starting, data=\(config.dataDir.path) port=\(config.port) certPort=\(config.certPort) injector=\(config.injector)")
        tls = try certs.loadIdentity()
        devices = DeviceStore(url: config.devicesFile)
        settings = SettingsStore(url: config.settingsFile)
        startLanguage()
        dedup = DedupCache(ttl: config.dedupSec)
        setInjector(config.injector)
        setPointerExclude(config.pointerExclude)
        lan = config.lanOverride ?? (config.pairing && settings.lan)
        axTrusted = AXIsProcessTrusted()
        startPanels()
        startMonitor()
        startKeyboardWatch()
        mainServer = WebServer(name: "https", port: config.port, identity: tls!.identity, chain: tls!.chain)
        mainServer!.delegate = self
        certServer = WebServer(name: "cert-http", port: config.certPort, identity: nil, secureHeaders: true)
        certServer!.delegate = self
        try applyLan()
        control = ControlServer(path: config.controlSocket.path) { [weak self] req in
            self?.handleControl(req) ?? ["ok": false, "error": "shutting_down"]
        }
        try control!.start()
        startPeriodic()
        log("ready: lan=\(lan) ax=\(axTrusted) devices=\(devices.devices.count)")
    }

    func startPeriodic() {
        let t = DispatchSource.makeTimerSource(queue: pdQueue)
        t.schedule(deadline: .now() + 2, repeating: 2)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timers.append(t)
        let lt = DispatchSource.makeTimerSource(queue: pdQueue)
        lt.schedule(deadline: .now() + 0.25, repeating: 0.25)
        lt.setEventHandler { [weak self] in
            self?.checkLeaseIdle()
            if self?.injectorMode == "post" { self?.postInjector.observeCursor() }
        }
        lt.resume()
        timers.append(lt)
    }

    /// 每 2 秒：辅助功能授权变化、系统读数推送、租约空闲等。
    func tick() {
        let ax = AXIsProcessTrusted()
        if ax != axTrusted {
            axTrusted = ax
            DispatchQueue.main.async { [keyboardWatch] in keyboardWatch.follow() }
            log("accessibility trust changed: ax=\(ax)")
            broadcastHostStatus()
            notify(.statusChanged)
        }
        checkClock()
        padLook()
        perfLook()
        periodicHooks()
    }

    /// 没有 RTC 的机器联网后时间会跳。跳出服务器证书的有效期就当场重签、重新监听；
    /// 根证书不变，配过的设备不用重配，已经连着的连接不断。
    func checkClock() {
        guard let cur = tls, !cur.custom, monoSec() >= certRetryAt, !certs.serverDatesOK() else { return }
        certRetryAt = monoSec() + 60
        log("tls: clock moved out of the server certificate's validity")
        do {
            let m = try certs.loadIdentity()
            tls = m
            mainServer?.identity = m.identity
            mainServer?.chain = m.chain
            try applyLan()
            certRetryAt = 0
        } catch { log("tls: reissue failed: \(error)") }
    }

    /// 弹系统的辅助功能提示（同时把本程序放进那张列表），并打开对应的设置页。勾不勾由用户决定。
    /// record 模式不弹，返回 false。
    func requestAX() -> Bool {
        guard injectorMode == "post", !axTrusted else { return false }
        log("accessibility: asking the user")
        DispatchQueue.main.async {
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
            if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(u) }
        }
        return true
    }

    func broadcastHostStatus() {
        for s in authedSessions() { s.conn.sendJSON(["type": "host.status", "ax": axTrusted, "lan": lan]) }
    }

    /// §1：运行中切换局域网接入。
    public func setLan(_ on: Bool) {
        guard on != lan else { return }
        lan = on
        settings.lan = on
        settings.save()
        log("lan access \(on ? "enabled" : "disabled")")
        broadcastHostStatus()
        if !on {
            for s in Array(sessions.values) where !s.conn.isLoopback {
                terminate(s, code: 1001, error: nil, reason: "lan disabled")
            }
            for c in (mainServer.map { Array($0.conns.values) } ?? []) where !c.isLoopback && c.userInfo == nil {
                c.close(code: 1001)
            }
            for c in (certServer.map { Array($0.conns.values) } ?? []) where !c.isLoopback {
                c.close(code: 1001)
            }
        }
        do { try applyLan() } catch { log("lan: rebind failed: \(error)") }
        notify(.statusChanged)
    }

    func applyLan() throws {
        try mainServer?.listen(host: lan ? "0.0.0.0" : "127.0.0.1")
        if lan { try certServer?.listen(host: "0.0.0.0") } else { certServer?.stopListening() }
    }

    /// 释放全部按键状态后退出进程。在 pdQueue 上调用。
    public func shutdown(reason: String) {
        log("shutting down (\(reason))")
        prepareShutdown()
        mainServer?.stopListening()
        certServer?.stopListening()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
    }

    // MARK: 地址

    /// 二维码/安装页里用的主机名。
    public func publicHost() -> String {
        tls?.publicHost ?? NetInfo.primaryIPv4() ?? "127.0.0.1"
    }

    public func publicBaseURL() -> String {
        let h = publicHost()
        return config.port == 443 ? "https://\(h)" : "https://\(h):\(config.port)"
    }

    public func certPageURL() -> String {
        "http://\(NetInfo.primaryIPv4() ?? "127.0.0.1"):\(config.certPort)/"
    }

    // MARK: WebServerDelegate

    public func route(_ req: HTTPRequest, conn: WSConn, server: WebServer) -> Route {
        if server === certServer { return routeCert(req) }
        if req.path == "/ws" {
            guard req.isWebSocketUpgrade else { return .response(HTTP.text(426, "websocket upgrade required")) }
            if let origin = req.header("origin") {
                guard originAllowed(origin: origin, hostHeader: req.header("host")) else {
                    log("ws conn \(conn.id) from \(conn.remoteIP): origin rejected")
                    return .response(HTTP.text(403, "forbidden origin"))
                }
            }
            return .upgrade
        }
        // No web client: "/" says how to connect, everything else is 404
        let head = req.method == "HEAD"
        guard req.method == "GET" || head else {
            return .response(HTTP.response(405, body: Data("method not allowed".utf8), extra: [("Allow", "GET, HEAD")]))
        }
        guard req.path == "/" else { return .response(HTTP.response(404, body: Data("not found".utf8), headOnly: head)) }
        return .response(HTTP.response(200, contentType: "text/html; charset=utf-8", body: Data(HTTP.landingPage.utf8), headOnly: head))
    }

    /// §1.1：Origin 必须等于 https://<Host 头>，且 Host 头的主机名属于本机名单。
    public func originAllowed(origin: String, hostHeader: String?) -> Bool {
        guard let hostHeader, !hostHeader.isEmpty else { return false }
        guard origin.lowercased() == "https://" + hostHeader.lowercased() else { return false }
        return PDHost.hostnameInList(hostHeader: hostHeader, names: NetInfo.localNames().union(tls?.publicHost.map { [$0.lowercased()] } ?? []))
    }

    public static func hostnameInList(hostHeader: String, names: Set<String>) -> Bool {
        var h = hostHeader.lowercased()
        if h.hasPrefix("[") { return false }          // 不接受 IPv6 字面量
        if let c = h.lastIndex(of: ":") {
            let p = h[h.index(after: c)...]
            guard !p.isEmpty, p.allSatisfy({ $0.isNumber }) else { return false }
            h = String(h[..<c])
        }
        return names.contains(h)
    }

    public func wsOpened(_ conn: WSConn) { sessionOpened(conn) }
    public func wsText(_ conn: WSConn, _ text: String) { sessionText(conn, text) }
    public func wsClosed(_ conn: WSConn) { sessionClosed(conn) }
    public func wsViolation(_ conn: WSConn, code: UInt16) { sessionViolation(conn, code: code) }

    // MARK: 证书安装服务（§9，8469 明文）

    func routeCert(_ req: HTTPRequest) -> Route {
        guard req.method == "GET" || req.method == "HEAD" else { return .response(HTTP.text(405, "method not allowed")) }
        let head = req.method == "HEAD"
        switch req.path {
        case "/", "/index.html":
            return .response(HTTP.response(200, contentType: "text/html; charset=utf-8", body: Data(certPageHTML().utf8), headOnly: head))
        case "/PocketDeck-CA.mobileconfig":
            guard let d = certs.mobileconfig() else { return .response(HTTP.text(404, "no certificate")) }
            return .response(HTTP.response(200, contentType: "application/x-apple-aspen-config", body: d,
                                           extra: [("Content-Disposition", "attachment; filename=\"PocketDeck-CA.mobileconfig\"")], headOnly: head))
        case "/PocketDeck-CA.crt":
            guard let d = certs.caDER() else { return .response(HTTP.text(404, "no certificate")) }
            return .response(HTTP.response(200, contentType: "application/x-x509-ca-cert", body: d,
                                           extra: [("Content-Disposition", "attachment; filename=\"PocketDeck-CA.crt\"")], headOnly: head))
        default:
            return .response(HTTP.response(404, body: Data("not found".utf8), headOnly: head))
        }
    }

    func certPageHTML() -> String {
        let base = publicBaseURL() + "/"
        let custom = tls?.custom == true
        let note = custom
            ? "<p>This Mac uses your own certificate, so the phone usually needs no profile. Open the address below.</p>"
            : ""
        return """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Install the PocketDeck certificate</title>
        <style>
        body{font:16px/1.6 -apple-system,system-ui,sans-serif;max-width:560px;margin:0 auto;padding:24px 18px;color:#1d1d1f;background:#fff}
        @media (prefers-color-scheme:dark){body{color:#f5f5f7;background:#111}a{color:#6cb4ff}}
        h1{font-size:22px;margin:0 0 16px}h2{font-size:17px;margin:24px 0 8px}
        a.btn{display:block;text-align:center;padding:14px;border-radius:12px;background:#0a84ff;color:#fff;text-decoration:none;font-weight:600;margin:10px 0}
        ol{padding-left:22px}code{word-break:break-all}.warn{font-size:14px;opacity:.75}
        </style></head><body>
        <h1>Install the PocketDeck certificate</h1>
        \(note)
        <p>The phone must trust the root certificate made by this Mac before it can connect securely. Once per phone.</p>
        <h2>iPhone / iPad</h2>
        <a class="btn" href="/PocketDeck-CA.mobileconfig">Download the profile</a>
        <ol>
        <li>Open this page in Safari, tap the button above and choose Allow.</li>
        <li>Open Settings, tap Profile Downloaded at the top and follow the steps.</li>
        <li>Go to Settings › General › About › Certificate Trust Settings and turn on full trust for PocketDeck Local CA. Without this step the page still does not open.</li>
        </ol>
        <h2>Android and other devices</h2>
        <a class="btn" href="/PocketDeck-CA.crt">Download the certificate (.crt)</a>
        <ol>
        <li>Then choose the file in Settings › Security › Encryption & credentials › Install a certificate › CA certificate. The menus differ a little between brands.</li>
        </ol>
        <h2>After installing</h2>
        <p>Open <a href="\(base)"><code>\(base)</code></a>, or scan the pairing code on the Mac.</p>
        <p class="warn">Note: this page uses plain HTTP. When installing for the first time, make sure the phone and the Mac are on your own network, where nobody can pose as this Mac. The certificate is used only to connect to this Mac.</p>
        </body></html>
        """
    }
}
