// 线上 JSON ↔ Wire.swift 类型的转换（internal）。协议 §5、§6、§8、§10。
import Foundation

typealias JSON = [String: Any]

enum WireCodec {
    static func encode(_ o: JSON) -> String? {
        guard JSONSerialization.isValidJSONObject(o),
              let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func decode(_ s: String) -> JSON? {
        guard let d = s.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? JSON
    }

    static func num(_ v: Any?) -> Double? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n.doubleValue
    }
    static func int(_ v: Any?) -> Int? { num(v).map { Int($0) } }
    static func bool(_ v: Any?) -> Bool? {
        guard let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        return n.boolValue
    }
    static func str(_ v: Any?) -> String? { v as? String }

    // MARK: 指针（§5.1）

    static func pointer(_ m: PointerMsg) -> JSON {
        switch m {
        case let .move(dx, dy): return ["ev": "move", "dx": dx, "dy": dy]
        case let .button(right, down, fresh): return ["ev": "button", "button": right ? "right" : "left", "down": down, "fresh": fresh]
        case let .scroll(dx, dy, phase): return ["ev": "scroll", "dx": dx, "dy": dy, "phase": phase.map { $0.rawValue as Any } ?? NSNull()]
        case let .magnify(phase, v): return ["ev": "gesture", "g": "mag", "phase": phase.rawValue, "v": v]
        case let .rotate(phase, v): return ["ev": "gesture", "g": "rot", "phase": phase.rawValue, "v": v]
        case .smartZoom: return ["ev": "gesture", "g": "smart", "phase": "e"]
        }
    }

    // MARK: 动作（§6）

    static func action(_ a: Action) -> JSON {
        switch a {
        case let .shortcut(keys): return ["type": "shortcut", "keys": keys]
        case let .launch(b): return ["type": "launch", "bundle_id": b]
        case let .activate(b, pid):
            var o: JSON = ["type": "activate"]
            if let b { o["bundle_id"] = b }
            if let pid { o["pid"] = pid }
            return o
        case let .system(op): return ["type": "system", "op": op]
        case let .ref(id): return ["type": "ref", "id": id]
        }
    }

    static func action(_ v: Any?) -> Action? {
        guard let o = v as? JSON, let t = o["type"] as? String else { return nil }
        switch t {
        case "shortcut": return (o["keys"] as? [String]).map { .shortcut(keys: $0) }
        case "launch": return (o["bundle_id"] as? String).map { .launch(bundleID: $0) }
        case "activate":
            let b = o["bundle_id"] as? String, p = int(o["pid"])
            return b == nil && p == nil ? nil : .activate(bundleID: b, pid: p)
        case "system": return (o["op"] as? String).map { .system(op: $0) }
        case "ref": return (o["id"] as? String).map { .ref(id: $0) }
        default: return nil
        }
    }

    // MARK: 面板（§8）

    static func item(_ v: Any?) -> Item? {
        guard let o = v as? JSON, let id = o["id"] as? String, let a = action(o["action"]) else { return nil }
        return Item(id: id, label: o["label"] as? String ?? id, icon: o["icon"] as? String, action: a)
    }

    static func items(_ v: Any?) -> [Item] { (v as? [Any] ?? []).compactMap(item) }

    static func deck(_ v: Any?) -> Deck? {
        guard let o = v as? JSON else { return nil }
        return Deck(id: o["id"] as? String ?? "", title: o["title"] as? String ?? "",
                    cols: int(o["cols"]) ?? 3, rows: int(o["rows"]) ?? 3, items: items(o["items"]))
    }

    static func context(_ v: Any?) -> AppContext? {
        guard let o = v as? JSON, let b = o["bundle_id"] as? String else { return nil }
        return AppContext(bundleID: b, name: o["name"] as? String ?? b)
    }

    static func sys(_ o: JSON) -> SysReading {
        let bat = o["battery"] as? JSON
        return SysReading(cpu: num(o["cpu"]), memUsed: num(o["mem_used"]), memTotal: num(o["mem_total"]),
                          batteryPct: num(bat?["pct"]), charging: bool(bat?["charging"]), temp: num(o["temp"]))
    }

    /// data:image/png;base64,… → PNG 字节
    static func dataURL(_ s: String) -> Data? {
        guard s.hasPrefix("data:"), let comma = s.firstIndex(of: ",") else { return nil }
        let meta = s[s.index(s.startIndex, offsetBy: 5)..<comma]
        guard meta.hasSuffix(";base64") else { return nil }
        return Data(base64Encoded: String(s[s.index(after: comma)...]), options: .ignoreUnknownCharacters)
    }
}
