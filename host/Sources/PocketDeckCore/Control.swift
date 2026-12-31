import Foundation

/// 本地控制口（§11）：Unix socket，0600，每行一条 JSON 请求、回一行 JSON。
public final class ControlServer {
    let path: String
    let handler: (JSONObject) -> JSONObject
    var fd: Int32 = -1
    var source: DispatchSourceRead?
    let ioQueue = DispatchQueue(label: "me.ariaki.pocketdeck.control", attributes: .concurrent)

    public init(path: String, handler: @escaping (JSONObject) -> JSONObject) {
        self.path = path; self.handler = handler
    }

    public func start() throws {
        unlink(path)
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            throw NSError(domain: "PocketDeck", code: 1, userInfo: [NSLocalizedDescriptionKey: "control socket path too long"])
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { p in
            for (i, b) in bytes.enumerated() { p[i] = b }
            p[bytes.count] = 0
        }
        // 先收紧 umask，避免 bind 与 chmod 之间短暂可被他人访问
        let old = umask(0o177)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        umask(old)
        guard rc == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        chmod(path, 0o600)
        guard listen(fd, 16) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
        src.setEventHandler { [weak self] in self?.acceptOne() }
        src.resume()
        source = src
        log("control: listening on \(path)")
    }

    public func stop() {
        source?.cancel(); source = nil
        if fd >= 0 { close(fd); fd = -1 }
        unlink(path)
    }

    func acceptOne() {
        let c = accept(fd, nil, nil)
        guard c >= 0 else { return }
        // 只允许同一用户
        var uid: uid_t = 0, gid: gid_t = 0
        if getpeereid(c, &uid, &gid) != 0 || uid != getuid() { close(c); return }
        ioQueue.async { [weak self] in self?.serve(c) }
    }

    func serve(_ c: Int32) {
        defer { close(c) }
        var tv = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var buf = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            while let nl = buf.firstIndex(of: 0x0A) {
                let line = String(decoding: buf[..<nl], as: UTF8.self)
                buf.removeSubrange(...nl)
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { continue }
                var resp: JSONObject
                if let req = parseJSONObject(trimmed) {
                    resp = pdQueue.sync { handler(req) }
                } else {
                    resp = ["ok": false, "error": "bad_json"]
                }
                let out = Array((jsonString(resp) + "\n").utf8)
                var off = 0
                while off < out.count {
                    let n = out[off...].withUnsafeBufferPointer { write(c, $0.baseAddress, $0.count) }
                    if n <= 0 { return }
                    off += n
                }
            }
            let n = read(c, &chunk, chunk.count)
            if n <= 0 { return }
            buf.append(contentsOf: chunk[0..<n])
            if buf.count > 1 << 20 { return }
        }
    }
}

extension PDHost {
    func handleControl(_ req: JSONObject) -> JSONObject {
        guard let cmd = req["cmd"] as? String else { return ["ok": false, "error": "missing_cmd"] }
        switch cmd {
        case "status":
            return ["ok": true, "ax": axTrusted, "lan": lan, "port": Int(config.port), "devices": devices.devices.count,
                    "connections": authedSessions().count,
                    "local_connected": authedSessions().contains { s in s.deviceId.flatMap { devices.find($0) }?.local == true }, "lease": leaseHolder ?? NSNull(),
                    "injector": injectorMode, "pending_pair": !pending.isEmpty]
        case "lan":
            guard let on = jsonBool(req["on"]) else { return ["ok": false, "error": "bad_args"] }
            setLan(on)
            return ["ok": true, "lan": lan]
        case "pair.new":
            let r = newPairCode()
            return ["ok": true, "url": r.url, "app_url": r.appURL, "expires": r.expires]
        case "pair.approve", "pair.deny":
            guard let r = resolvePending(approve: cmd == "pair.approve") else { return ["ok": false, "error": "no_pending"] }
            var o: JSONObject = ["ok": true]
            if cmd == "pair.approve" { o["device_id"] = r["device_id"] }
            return o
        case "pair.local":
            guard let raw = req["name"] as? String else { return ["ok": false, "error": "bad_args"] }
            let name = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
            guard !name.isEmpty else { return ["ok": false, "error": "bad_args"] }
            return pairLocal(name: name)
        case "devices":
            return ["ok": true, "devices": devices.devices.map { $0.publicJSON }]
        case "revoke":
            guard let id = req["device_id"] as? String else { return ["ok": false, "error": "bad_args"] }
            return revoke(id) ? ["ok": true] : ["ok": false, "error": "unknown_device"]
        case "injector":
            guard let m = req["mode"] as? String, m == "post" || m == "record" else { return ["ok": false, "error": "bad_args"] }
            setInjector(m)
            return ["ok": true, "injector": injectorMode]
        case "ax.request":
            return ["ok": true, "ax": axTrusted, "asked": requestAX()]
        case "pointer.exclude":
            // 不带 display 只查询；字符串 = 设置；null = 取消
            if let v = req["display"] {
                if v is NSNull { setPointerExclude(nil) }
                else if let s = v as? String, !s.isEmpty { setPointerExclude(s) }
                else { return ["ok": false, "error": "bad_args"] }
            }
            return pointerExcludeJSON()
        case "events":
            var since = 0
            if let v = req["since"], !(v is NSNull) {
                guard let i = jsonInt(v) else { return ["ok": false, "error": "bad_args"] }
                since = i
            }
            let (evs, next) = eventLog.since(since)
            return ["ok": true, "events": evs, "next": next]
        case "keystate":
            return ["ok": true, "devices": keystateJSON()]
        case "context":
            guard let b = req["bundle_id"] as? String else { return ["ok": false, "error": "bad_args"] }
            let name = req["name"] as? String ?? b
            frontAppChanged(bundleId: b, name: name, source: "ctl")
            return ["ok": true, "panel": currentPanel?.id ?? NSNull(), "rev": panelRev]
        case "panels.reload":
            let r = reloadPanels()
            return ["ok": true, "loaded": r.loaded, "rejected": r.rejected]
        case "touchbar":
            return touchBarStatusJSON()
        case "ayn":
            return aynJSON(req)
        case "pad":
            return padControl(req)
        case "monitor":
            return monitorStatusJSON()
        case "focus":
            // 测试用：假装焦点进了 / 离开了文字框
            guard let on = jsonBool(req["editing"]) else { return ["ok": false, "error": "bad_args"] }
            setEditing(on)
            return ["ok": true]
        case "quit":
            pdQueue.async { [weak self] in self?.shutdown(reason: "ctl quit") }
            return ["ok": true]
        default:
            return ["ok": false, "error": "unknown_cmd"]
        }
    }
}
