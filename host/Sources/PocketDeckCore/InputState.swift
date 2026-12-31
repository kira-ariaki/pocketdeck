import Foundation

/// §11.1 事件记录：内存环形缓冲。post 与 record 模式写同一份。
public struct EventLog {
    public let capacity: Int
    private var buf: [JSONObject] = []
    public private(set) var nextN = 1

    public init(capacity: Int = 5000) { self.capacity = capacity }

    public mutating func append(device: String, kind: String, fields: JSONObject) {
        var e = fields
        e["n"] = nextN; e["t"] = nowMs(); e["device"] = device; e["kind"] = kind
        nextN += 1
        buf.append(e)
        if buf.count > capacity { buf.removeFirst(buf.count - capacity) }
    }

    /// 序号 ≥ since 的事件，以及下一个序号。
    public func since(_ since: Int) -> ([JSONObject], Int) {
        (buf.filter { ($0["n"] as? Int ?? 0) >= since }, nextN)
    }

    public var count: Int { buf.count }
}

/// §5.4 / §11.2 按设备记录的按下状态。
public struct DeviceInputState: Equatable {
    public var keys = Set<Int>()
    public var buttons = Set<String>()
    /// nil / "finger" / "momentum"
    public var scroll: String?
    public var gestures = Set<String>()

    public init() {}

    public var isEmpty: Bool { keys.isEmpty && buttons.isEmpty && scroll == nil && gestures.isEmpty }

    public var drag: String? { buttons.contains("left") ? "left" : (buttons.contains("right") ? "right" : nil) }

    public mutating func applyKey(code: Int, down: Bool) {
        if down { keys.insert(code) } else { keys.remove(code) }
    }

    public mutating func applyButton(_ b: String, down: Bool) {
        if down { buttons.insert(b) } else { buttons.remove(b) }
    }

    public mutating func applyScroll(phase: String?) {
        switch phase {
        case "b", "c": scroll = "finger"
        case "e": if scroll == "finger" { scroll = nil }
        case "mb", "mc": scroll = "momentum"
        case "me": if scroll == "momentum" { scroll = nil }
        default: break      // 普通滚轮不改相位状态
        }
    }

    public mutating func applyGesture(_ g: String, phase: String?) {
        guard g != "smart" else { return }
        switch phase {
        case "b", "c": gestures.insert(g)
        case "e": gestures.remove(g)
        default: break
        }
    }

    /// 补发释放所需的事件（kind, 字段），顺序：键（升序）→ 鼠标键 → 滚动 → 手势（字母序）。
    public func releaseEvents() -> [(String, JSONObject)] {
        var out = [(String, JSONObject)]()
        for k in keys.sorted() { out.append(("key", ["code": k, "down": false, "mods": [String](), "rep": false, "release": true])) }
        for b in buttons.sorted() { out.append(("button", ["button": b, "down": false, "clicks": 1, "release": true])) }
        if scroll == "finger" { out.append(("scroll", ["dx": 0, "dy": 0, "phase": "e", "release": true])) }
        if scroll == "momentum" { out.append(("scroll", ["dx": 0, "dy": 0, "phase": "me", "release": true])) }
        for g in gestures.sorted() { out.append(("gesture", ["g": g, "phase": "e", "v": g == "smart" ? NSNull() : 0, "release": true])) }
        return out
    }

    public var json: JSONObject {
        ["keys": keys.sorted(), "buttons": buttons.sorted(), "scroll": scroll ?? NSNull(), "gestures": gestures.sorted()]
    }
}

/// §5.1 连击数：同一个键这次按下距上次按下 ≤0.4 秒、其间光标累计移动 ≤6 点 → +1，否则 1；fresh 强制 1。
public struct ClickTracker {
    var lastButton: String?
    var lastDownTime: Double = -.infinity
    var moved: Double = 0
    var count = 0
    /// 每个键最近一次按下的连击数，抬起时沿用。
    var downClicks: [String: Int] = [:]

    public init() {}

    public mutating func moved(dx: Double, dy: Double) { moved += (dx * dx + dy * dy).squareRoot() }

    public mutating func down(_ b: String, at t: Double, fresh: Bool) -> Int {
        if !fresh && lastButton == b && t - lastDownTime <= 0.4 && moved <= 6 { count += 1 } else { count = 1 }
        lastButton = b; lastDownTime = t; moved = 0
        downClicks[b] = count
        return count
    }

    public mutating func up(_ b: String) -> Int { downClicks[b] ?? 1 }
}
