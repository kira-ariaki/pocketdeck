import Foundation
import Carbon

/// Thor 的 AYN 键（§15，PD_AYN_KEY=1 才启用）。内核 thor-ayn=1 把它变成 Ctrl+Opt+Cmd+F13 的真实按下和抬起，
/// 这里用 RegisterEventHotKey 接，不需要辅助功能授权，也不改前台应用。
final class AynKey {
    var press = AynPress()
    var hotKey: EventHotKeyRef?
    var handler: EventHandlerRef?
    /// 注册结果；nil = 还没注册
    var status: OSStatus?
    var shorts = 0, longs = 0
}

extension PDHost {
    /// 主线程调用
    public func startAynKey() {
        guard config.aynKey, ayn.handler == nil else { return }
        let kinds = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        var st = InstallEventHandler(GetEventDispatcherTarget(), { _, ev, ctx in
            guard let ev, let ctx else { return OSStatus(eventNotHandledErr) }
            let down = GetEventKind(ev) == UInt32(kEventHotKeyPressed), t = monoSec()
            let host = Unmanaged<PDHost>.fromOpaque(ctx).takeUnretainedValue()
            pdQueue.async { host.aynEdge(down: down, at: t) }
            return noErr
        }, kinds.count, kinds, Unmanaged.passUnretained(self).toOpaque(), &ayn.handler)
        if st == noErr {
            let id = EventHotKeyID(signature: 0x5044_4159, id: 1)      // 'PDAY'
            st = RegisterEventHotKey(UInt32(kVK_F13), UInt32(controlKey | optionKey | cmdKey), id,
                                     GetEventDispatcherTarget(), 0, &ayn.hotKey)
        }
        let result = st
        pdQueue.async { self.ayn.status = result }
        log("ayn: hot key status \(result)")
    }

    // MARK: 以下都在 pdQueue 上

    func aynEdge(down: Bool, at t: Double) { aynAct(down ? ayn.press.down(at: t) : ayn.press.up(at: t)) }

    func aynAct(_ a: AynPress.Act) {
        switch a {
        case .none: break
        case .arm(let g):
            pdQueue.asyncAfter(deadline: .now() + AynPress.longSec) { [weak self] in
                guard let self else { return }
                self.aynAct(self.ayn.press.timeout(g))
            }
        case .short:
            ayn.shorts += 1
            record("ayn", "system", ["op": "launchpad_toggle"])
            if let e = injector.system("launchpad_toggle") { log("ayn: launchpad failed: \(e)") }
        case .long:
            ayn.longs += 1
            let shells = authedSessions().filter { s in s.deviceId.flatMap { devices.find($0) }?.local == true }
            for s in shells { s.conn.sendJSON(["type": "deck.toggle"]) }
            if shells.isEmpty { log("ayn: long press, no local shell connected") }
        }
    }

    /// 控制口 `ayn`：不带 press 只查询；press 为 short / long 时当作按了一次
    func aynJSON(_ req: JSONObject) -> JSONObject {
        if let p = req["press"] {
            guard let s = p as? String, s == "short" || s == "long" else { return ["ok": false, "error": "bad_args"] }
            guard config.aynKey else { return ["ok": false, "error": "off"] }
            aynAct(s == "short" ? .short : .long)
        }
        let status: Any = ayn.status.map { Int($0) } ?? NSNull()
        return ["ok": true, "on": config.aynKey, "status": status, "shorts": ayn.shorts, "longs": ayn.longs]
    }
}
