import Foundation

extension PDHost {
    /// 已鉴权连接的消息分发。
    func dispatch(_ s: Session, _ type: String, _ o: JSONObject) throws {
        switch type {
        case "ping":
            pong(s, o)
        case "input.pointer", "input.key", "input.text":
            try handleInputMessage(s, type, o)
        case "input.release_all":
            if let d = s.deviceId { releaseDevice(d, reason: "release_all") }
            touchBarRelease(s, reason: "release_all")
        case "touchbar.subscribe":
            touchBarSubscribe(s, on: try reqBool(o, "on"))
        case "touchbar.touch":
            try handleTouchBarTouch(s, o)
        case "lease.release":
            if let d = s.deviceId, leaseHolder == d { setLease(nil, reason: "lease.release") }
        case "action.invoke":
            try handleAction(s, o)
        case "panel.resync":
            sendSnapshot(s)
        case "sys.subscribe":
            let on = try reqBool(o, "on")
            s.sysSubscribed = on
            if on { sendSys(to: [s]) }
        case "mon.subscribe":
            monSubscribe(s, on: try reqBool(o, "on"))
        case "kbd.subscribe":
            kbdSubscribe(s, on: try reqBool(o, "on"), focus: try optBool(o, "focus"))
        case "ime.next":
            try handleImeNext(s, o)
        case "pad.set":
            try handlePadSet(s, o)
        case "perf.set":
            try handlePerfSet(s, o)
        case "lang.set":
            try handleLangSet(s, o)
        case "volume.set":
            try handleVolumeSet(s, o)
        case "hello":
            throw FieldError(field: "type")
        default:
            s.error("unknown_type", "unknown message type", refSeq: o["seq"])
        }
    }
}
