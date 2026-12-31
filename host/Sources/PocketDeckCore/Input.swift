import Foundation

extension PDHost {
    // MARK: 注入模式

    func setInjector(_ m: String) {
        injectorMode = m == "record" ? "record" : "post"
        injector = injectorMode == "record" ? recordInjector : postInjector
        log("injector: \(injectorMode)")
    }

    /// 写事件记录（两种模式一致）。
    func record(_ device: String, _ kind: String, _ fields: JSONObject) {
        eventLog.append(device: device, kind: kind, fields: fields)
    }

    // MARK: 字段读取（类型错 → FieldError → 4000）

    func reqNumber(_ o: JSONObject, _ k: String) throws -> Double {
        guard let v = jsonNumber(o[k]) else { throw FieldError(field: k) }
        return v
    }

    func optNumber(_ o: JSONObject, _ k: String, _ d: Double = 0) throws -> Double {
        guard let raw = o[k], !(raw is NSNull) else { return d }
        guard let v = jsonNumber(raw) else { throw FieldError(field: k) }
        return v
    }

    func reqBool(_ o: JSONObject, _ k: String) throws -> Bool {
        guard let v = jsonBool(o[k]) else { throw FieldError(field: k) }
        return v
    }

    func optBool(_ o: JSONObject, _ k: String) throws -> Bool {
        guard let raw = o[k], !(raw is NSNull) else { return false }
        guard let v = jsonBool(raw) else { throw FieldError(field: k) }
        return v
    }

    func reqEnum(_ o: JSONObject, _ k: String, _ allowed: Set<String>) throws -> String {
        guard let s = o[k] as? String, allowed.contains(s) else { throw FieldError(field: k) }
        return s
    }

    /// 可为 null 的相位。
    func optPhase(_ o: JSONObject, _ k: String, _ allowed: Set<String>) throws -> String? {
        guard let raw = o[k], !(raw is NSNull) else { return nil }
        guard let s = raw as? String, allowed.contains(s) else { throw FieldError(field: k) }
        return s
    }

    func checkSeq(_ o: JSONObject) throws -> Any? {
        guard let raw = o["seq"], !(raw is NSNull) else { return nil }
        guard jsonInt(raw) != nil else { throw FieldError(field: "seq") }
        return raw
    }

    // MARK: 消息处理

    func handleInputMessage(_ s: Session, _ type: String, _ o: JSONObject) throws {
        let seq = try checkSeq(o)
        guard let dev = s.deviceId else { return }
        // 先做完整的字段校验，再判权限、租约
        switch type {
        case "input.pointer":
            let ev = try reqEnum(o, "ev", ["move", "button", "scroll", "gesture"])
            let parsed = try parsePointer(ev, o)
            guard s.scopes.contains("input") else { s.error("forbidden", "no input permission", refSeq: seq); return }
            guard acquireLease(s, dev, seq: seq) else { return }
            applyPointer(dev, parsed)
        case "input.key":
            guard let code = jsonInt(o["code"]), (0...0xFFFF).contains(code) else { throw FieldError(field: "code") }
            let down = try reqBool(o, "down")
            let rep = try optBool(o, "rep")
            var mods = [String]()
            if let raw = o["mods"], !(raw is NSNull) {
                guard let arr = raw as? [Any] else { throw FieldError(field: "mods") }
                for m in arr {
                    guard let ms = m as? String, ["cmd", "shift", "opt", "ctrl", "fn"].contains(ms) else { throw FieldError(field: "mods") }
                    if !mods.contains(ms) { mods.append(ms) }
                }
            }
            mods.sort()
            guard s.scopes.contains("input") else { s.error("forbidden", "no input permission", refSeq: seq); return }
            var st = states[dev] ?? DeviceInputState()
            st.applyKey(code: code, down: down)
            states[dev] = st
            record(dev, "key", ["code": code, "down": down, "mods": mods, "rep": rep])
            injector.key(code: code, down: down, mods: mods, rep: rep)
        case "input.text":
            guard let str = o["s"] as? String else { throw FieldError(field: "s") }
            guard s.scopes.contains("input") else { s.error("forbidden", "no input permission", refSeq: seq); return }
            if str.unicodeScalars.count > 2000 { s.error("too_long", "at most 2000 characters per message", refSeq: seq); return }
            record(dev, "text", ["s": str])
            injector.text(str)
        default: break
        }
    }

    enum Pointer {
        case move(Double, Double)
        case button(String, Bool, Bool)
        case scroll(Double, Double, String?)
        case gesture(String, String?, Double?)
    }

    func parsePointer(_ ev: String, _ o: JSONObject) throws -> Pointer {
        switch ev {
        case "move":
            return .move(try reqNumber(o, "dx"), try reqNumber(o, "dy"))
        case "button":
            return .button(try reqEnum(o, "button", ["left", "right"]), try reqBool(o, "down"), try optBool(o, "fresh"))
        case "scroll":
            return .scroll(try optNumber(o, "dx"), try optNumber(o, "dy"), try optPhase(o, "phase", ["b", "c", "e", "mb", "mc", "me"]))
        default:
            let g = try reqEnum(o, "g", ["mag", "rot", "smart"])
            let ph = try optPhase(o, "phase", ["b", "c", "e"])
            var v: Double? = nil
            if g != "smart" { v = try optNumber(o, "v") }
            return .gesture(g, ph, v)
        }
    }

    func applyPointer(_ dev: String, _ p: Pointer) {
        var st = states[dev] ?? DeviceInputState()
        switch p {
        case .move(let dx, let dy):
            clickTracker.moved(dx: dx, dy: dy)
            let drag = st.drag
            record(dev, "move", ["dx": dx, "dy": dy, "drag": drag ?? NSNull()])
            injector.move(dx: dx, dy: dy, drag: drag)
        case .button(let b, let down, let fresh):
            let clicks = down ? clickTracker.down(b, at: monoSec(), fresh: fresh) : clickTracker.up(b)
            st.applyButton(b, down: down)
            record(dev, "button", ["button": b, "down": down, "clicks": clicks])
            injector.button(b, down: down, clicks: clicks)
        case .scroll(let dx, let dy, let ph):
            st.applyScroll(phase: ph)
            record(dev, "scroll", ["dx": dx, "dy": dy, "phase": ph ?? NSNull()])
            injector.scroll(dx: dx, dy: dy, phase: ph)
        case .gesture(let g, let ph, let v):
            st.applyGesture(g, phase: ph)
            record(dev, "gesture", ["g": g, "phase": ph ?? NSNull(), "v": v ?? NSNull()])
            injector.gesture(g, phase: ph, v: v)
        }
        states[dev] = st.isEmpty ? nil : st
        leaseLastActivity = monoSec()
    }

    // MARK: 租约（§5.2）

    func leaseJSON(for dev: String) -> JSONObject {
        ["held": leaseHolder == dev, "by_other": leaseHolder != nil && leaseHolder != dev]
    }

    /// 返回 true 表示本设备持有（或刚取得）租约。
    func acquireLease(_ s: Session, _ dev: String, seq: Any?) -> Bool {
        if leaseHolder == dev { return true }
        if leaseHolder == nil {
            setLease(dev, reason: "first pointer message")
            return true
        }
        if s.leaseErr.fire(now: monoSec()) { s.error("lease_held", "another device is using the pointer", refSeq: seq) }
        return false
    }

    func setLease(_ dev: String?, reason: String) {
        guard dev != leaseHolder else { return }
        leaseHolder = dev
        leaseLastActivity = monoSec()
        log(dev != nil ? "lease: acquired by \(dev!) (\(reason))" : "lease: released (\(reason))")
        for s in authedSessions() {
            guard let d = s.deviceId else { continue }
            var m = leaseJSON(for: d); m["type"] = "lease"
            s.conn.sendJSON(m)
        }
        notify(.statusChanged)
    }

    /// 静默断线（protocol §10）：已鉴权连接连续 idleSec 秒没收到任何帧，按断开处理并补发释放。
    func checkSilentPeers() {
        let now = monoSec()
        for s in authedSessions() where now - s.conn.lastFrameAt >= config.idleSec {
            log("ws conn \(s.conn.id): silent for \(Int(now - s.conn.lastFrameAt))s, treating as disconnected")
            terminate(s, code: 1001, error: nil, reason: "silent \(Int(config.idleSec))s")
        }
    }

    func checkLeaseIdle() {
        checkSilentPeers()
        guard let h = leaseHolder else { return }
        let held = !(states[h]?.buttons.isEmpty ?? true)
        if !held && monoSec() - leaseLastActivity >= config.leaseIdleSec {
            setLease(nil, reason: "idle \(Int(config.leaseIdleSec))s")
        }
    }

    // MARK: 释放（§5.4）

    /// 对设备补发全部抬起与收尾事件，返回补发条数。
    @discardableResult
    func releaseDevice(_ dev: String, reason: String) -> Int {
        guard let st = states[dev], !st.isEmpty else { return 0 }
        let evs = st.releaseEvents()
        for (kind, f) in evs {
            record(dev, kind, f)
            switch kind {
            case "key": injector.key(code: f["code"] as! Int, down: false, mods: [], rep: false)
            case "button": injector.button(f["button"] as! String, down: false, clicks: 1)
            case "scroll": injector.scroll(dx: 0, dy: 0, phase: f["phase"] as? String)
            case "gesture": injector.gesture(f["g"] as! String, phase: "e", v: 0)
            default: break
            }
        }
        states[dev] = nil
        log("release: \(dev) sent \(evs.count) release event(s) (\(reason))")
        return evs.count
    }

    func releaseAll(reason: String) {
        for d in states.keys.sorted() { releaseDevice(d, reason: reason) }
    }

    func deviceDisconnected(_ dev: String, session: Session) {
        releaseDevice(dev, reason: "disconnect")
        if leaseHolder == dev { setLease(nil, reason: "holder disconnected") }
    }

    func keystateJSON() -> JSONObject {
        var o = JSONObject()
        for (d, st) in states where !st.isEmpty { o[d] = st.json }
        return o
    }

    func prepareShutdown() {
        padStop()
        releaseAll(reason: "quit")
        if leaseHolder != nil { setLease(nil, reason: "quit") }
    }

    /// Mac 将要睡眠：补发全部释放（§5.4）。
    public func systemWillSleep() {
        log("system will sleep")
        padStop()
        releaseAll(reason: "sleep")
        if leaseHolder != nil { setLease(nil, reason: "sleep") }
    }
}
