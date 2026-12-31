import Darwin
import Foundation

/// Thor 手柄（§16，PD_PAD=1 才启用）。状态读内核 `kern.thor_pad`，键位和模式写 `kern.thor_pad_ctl`。
/// 桌面模式要每 2 秒内续一次，Host 退出或卡死后内核自己把手柄还给游戏。
final class PadLink {
    var map = PadMap()
    var timer: DispatchSourceTimer?
    var present = false, byPosition = false
    var leaseAt = -Double.infinity, stale = false
    // 两处可替换：测试不碰内核
    var read: () -> PadState? = {
        var b = [UInt8](repeating: 0, count: 32), n = 32
        return sysctlbyname("kern.thor_pad", &b, &n, nil, 0) == 0 && n == 32 ? PadState(bytes: b) : nil
    }
    var write: (Int32) -> Bool = { v in
        var v = v
        return sysctlbyname("kern.thor_pad_ctl", nil, nil, &v, MemoryLayout<Int32>.size) == 0
    }
}

extension PDHost {
    static let padDevice = "pad"

    // MARK: 都在 pdQueue 上

    /// 启动时和每 2 秒调一次：内核开机约 25 秒后才有这个接口
    func padLook() {
        guard config.pad, !pad.present, pad.read() != nil else { return }
        pad.present = true
        pad.byPosition = jsonBool(settings.extra["pad_position"]) ?? false
        _ = padWrite()
        log("pad: found, layout \(pad.byPosition ? "position" : "label")")
        padSchedule()
        sendPad()
    }
    /// 桌面模式 125 Hz；游戏模式只等换模式的长按，10 Hz
    private func padSchedule() {
        pad.timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: pdQueue), every = pad.map.desktop ? 0.008 : 0.1
        t.schedule(deadline: .now() + every, repeating: every, leeway: .milliseconds(pad.map.desktop ? 1 : 20))
        t.setEventHandler { [weak self] in self?.padPoll(at: monoSec()) }
        t.resume()
        pad.timer = t
    }
    private func padWrite() -> Bool { pad.write((pad.byPosition ? 1 : 0) | (pad.map.desktop ? 2 : 0)) }

    func padPoll(at t: Double) {
        guard let s = pad.read(), s.frames > 0, s.ageMs < 200 else {
            if !pad.stale { pad.stale = true; padApply(pad.map.release()) }
            return
        }
        pad.stale = false
        if pad.map.desktop, t - pad.leaseAt >= 0.5 { pad.leaseAt = t; _ = padWrite() }
        padApply(pad.map.step(s, at: t))
    }

    /// 返回错误码，nil = 换好了
    @discardableResult
    func padSet(desktop: Bool? = nil, byPosition: Bool? = nil) -> String? {
        guard pad.present else { return "no_pad" }
        // 没授权时事件会被系统丢掉：换过去手柄就两头都没用了
        if desktop == true, injectorMode == "post", !axTrusted { log("pad: desktop mode refused, no accessibility"); sendPad(refused: true); return "no_ax" }
        if let p = byPosition, p != pad.byPosition {
            pad.byPosition = p
            settings.extra["pad_position"] = p
            settings.save()
        }
        if let d = desktop, d != pad.map.desktop {
            padApply(pad.map.set(desktop: d))
            pad.leaseAt = -.infinity
            padSchedule()
            log("pad: \(d ? "desktop" : "game") mode")
        }
        let ok = padWrite()
        sendPad()
        return ok ? nil : "sysctl"
    }

    private func padKey(_ code: Int, _ down: Bool, _ mods: [String] = [], rep: Bool = false) {
        var st = states[Self.padDevice] ?? DeviceInputState()
        st.applyKey(code: code, down: down)
        states[Self.padDevice] = st.isEmpty ? nil : st
        record(Self.padDevice, "key", ["code": code, "down": down, "mods": mods, "rep": rep])
        injector.key(code: code, down: down, mods: mods, rep: rep)
    }
    private func padSystem(_ op: String) {
        record(Self.padDevice, "system", ["op": op])
        if let e = injector.system(op) { log("pad: \(op) failed: \(e)") }
    }
    private func padApply(_ outs: [PadOut]) {
        for o in outs {
            switch o {
            case .move(let x, let y): applyPointer(Self.padDevice, .move(x, y))
            case .scroll(let x, let y): applyPointer(Self.padDevice, .scroll(x, y, nil))
            case .button(let b, let down): applyPointer(Self.padDevice, .button(b, down, false))
            case .key(let c, let down, let rep): padKey(c, down, rep: rep)
            case .back:
                let k = PadMap.backKey(context.bundleId)
                padKey(k.code, true, k.mods); padKey(k.code, false, k.mods)
            case .keyboard: for s in localShells() { s.conn.sendJSON(["type": "deck.page", "page": "keyboard"]) }
            case .missionControl: padSystem("mission_control")
            case .launchpad: padSystem("launchpad_toggle")
            case .toggle: padSet(desktop: !pad.map.desktop)
            }
        }
    }

    /// 睡眠、退出：松开全部，手柄还给游戏
    func padStop() { if pad.present, pad.map.desktop { padSet(desktop: false) } }

    // MARK: 消息

    func localShells() -> [Session] { authedSessions().filter { s in s.deviceId.flatMap { devices.find($0) }?.local == true } }
    func padJSON(refused: Bool = false) -> JSONObject {
        ["type": "pad", "desktop": pad.map.desktop, "layout": pad.byPosition ? "position" : "label", "refused": refused]
    }
    func sendPad(refused: Bool = false) {
        guard pad.present else { return }
        for s in localShells() { s.conn.sendJSON(padJSON(refused: refused)) }
    }
    /// nil = 字段不对
    static func padLayout(_ v: Any?) -> Bool?? {
        guard let v, !(v is NSNull) else { return .some(nil) }
        return (v as? String).flatMap { ["label": false, "position": true][$0] }.map { .some($0) }
    }
    func handlePadSet(_ s: Session, _ o: JSONObject) throws {
        let seq = try checkSeq(o)
        guard let layout = Self.padLayout(o["layout"]) else { throw FieldError(field: "layout") }
        let desktop: Bool? = o["desktop"] == nil ? nil : try reqBool(o, "desktop")
        guard s.scopes.contains("input") else { s.error("forbidden", "no input permission", refSeq: seq); return }
        padSet(desktop: desktop, byPosition: layout)
    }
    /// 控制口 `pad`
    func padControl(_ req: JSONObject) -> JSONObject {
        guard let layout = Self.padLayout(req["layout"]) else { return ["ok": false, "error": "bad_args"] }
        let desktop = jsonBool(req["desktop"])
        if req["desktop"] != nil, desktop == nil { return ["ok": false, "error": "bad_args"] }
        if desktop != nil || layout != nil, let e = padSet(desktop: desktop, byPosition: layout) { return ["ok": false, "error": e] }
        var o = padJSON()
        o["type"] = nil; o["refused"] = nil
        o["ok"] = true; o["on"] = config.pad; o["present"] = pad.present
        let s = pad.read()
        o["buttons"] = s.map { Int($0.buttons) as Any } ?? NSNull()
        o["frames"] = s.map { Int($0.frames) as Any } ?? NSNull()
        return o
    }
}
