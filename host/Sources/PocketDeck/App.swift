import AppKit
import PocketDeckCore

var signalSources: [DispatchSourceSignal] = []
var menuBar: MenuBarUI?

extension PDHost {
    /// AppKit 一侧的挂接（菜单栏、通知）。
    func attachAppKit(noUI: Bool) {
        if !noUI { menuBar = MenuBarUI(host: self, showsPairing: config.pairing) }
        startAynKey()
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [weak self] _ in
            pdQueue.sync { self?.systemWillSleep() }
        }
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let b = app.bundleIdentifier else { return }
            let name = app.localizedName ?? b
            pdQueue.async {
                self?.frontAppChanged(bundleId: b, name: name, source: "workspace")
                self?.refreshApps(reason: "activate")
            }
        }
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                pdQueue.async { self?.refreshApps(reason: "workspace") }
            }
        }
    }
}

/// `PocketDeck ctl '<json>'`：连控制口发一行、读一行。退出码 0/1/2（§11.0）。
func runCtl(_ rest: [String]) -> Int32 {
    guard let req = rest.first else {
        FileHandle.standardError.write(Data("usage: PocketDeck ctl '<json>'\n".utf8))
        return 2
    }
    let cfg = Config.fromEnvironment()
    let path = cfg.controlSocket.path
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return 2 }
    defer { close(fd) }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return 2 }
    withUnsafeMutableBytes(of: &addr.sun_path) { p in
        for (i, b) in bytes.enumerated() { p[i] = b }
        p[bytes.count] = 0
    }
    let ok = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
        }
    }
    guard ok else {
        FileHandle.standardError.write(Data("cannot connect to \(path)\n".utf8))
        return 2
    }
    var tv = timeval(tv_sec: 30, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    let line = Array((req.replacingOccurrences(of: "\n", with: " ") + "\n").utf8)
    var off = 0
    while off < line.count {
        let n = line[off...].withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
        if n <= 0 { return 2 }
        off += n
    }
    var resp = [UInt8]()
    var buf = [UInt8](repeating: 0, count: 65536)
    while true {
        let n = read(fd, &buf, buf.count)
        if n <= 0 { break }
        resp.append(contentsOf: buf[0..<n])
        if resp.last == 0x0A { break }
    }
    guard !resp.isEmpty else { return 2 }
    let text = String(decoding: resp, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    print(text)
    if let o = parseJSONObject(text), jsonBool(o["ok"]) == true { return 0 }
    return 1
}
