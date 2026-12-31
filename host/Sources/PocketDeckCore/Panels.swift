import Foundation

/// keycodes.json（运行时从包里读）。
public struct Keymap {
    public let keys: [String: Int]
    public let modifiers: [String: Int]

    public init(keys: [String: Int], modifiers: [String: Int]) { self.keys = keys; self.modifiers = modifiers }

    public static func load(_ url: URL) throws -> Keymap {
        let d = try Data(contentsOf: url)
        guard let o = try JSONSerialization.jsonObject(with: d) as? JSONObject,
              let k = o["keys"] as? [String: Any], let m = o["modifiers"] as? [String: Any] else {
            throw NSError(domain: "PocketDeck", code: 2, userInfo: [NSLocalizedDescriptionKey: "keycodes.json malformed"])
        }
        return Keymap(keys: k.compactMapValues { jsonInt($0) }, modifiers: m.compactMapValues { jsonInt($0) })
    }

    /// shortcut 的 keys 拆成 (主键码, 修饰键名排序)。要求恰好一个主键；修饰键名不能重复也行（去重）。
    public func resolveShortcut(_ keys: [String]) -> (code: Int, mods: [String])? {
        var main: Int?
        var mods = Set<String>()
        for k in keys {
            if modifiers[k] != nil { mods.insert(k); continue }
            guard let c = self.keys[k], main == nil else { return nil }
            main = c
        }
        guard let m = main else { return nil }
        return (m, mods.sorted())
    }
}

public struct PanelItem {
    public let id: String
    public let label: String
    public let icon: String?
    public let action: JSONObject

    public var json: JSONObject { ["id": id, "label": label, "icon": icon ?? NSNull(), "action": action] }
}

public struct Panel {
    public let id: String
    public let title: String
    public let bundleIds: [String]
    public let strip: [PanelItem]
    public let cols: Int
    public let rows: Int
    public let items: [PanelItem]
    public var builtin = true

    /// Built-in panels follow the UI language; user panels are sent as written.
    private func shown(_ i: PanelItem) -> JSONObject {
        var j = i.json
        if builtin { j["label"] = ht(i.label) }
        return j
    }
    public var stripJSON: [JSONObject] { strip.map(shown) }
    public var deckJSON: JSONObject {
        ["id": id, "title": builtin ? ht(title) : title, "cols": cols, "rows": rows, "items": items.map(shown)]
    }

    public func item(_ id: String) -> PanelItem? { strip.first { $0.id == id } ?? items.first { $0.id == id } }
}

public let systemOps: Set<String> = ["volume_up", "volume_down", "mute", "brightness_up", "brightness_down", "play_pause",
                                     "next_track", "prev_track", "mission_control", "app_expose", "show_desktop",
                                     "launchpad", "lock_screen"]

public struct PanelValidationError: Error, CustomStringConvertible {
    public let reason: String
    public var description: String { reason }
}

/// §8.2 面板校验。
public enum PanelValidator {
    static func fail(_ s: String) -> PanelValidationError { PanelValidationError(reason: s) }

    /// 校验动作对象（面板内，不含 ref）。返回错误原因或 nil。
    public static func checkAction(_ a: Any?, keymap: Keymap, allowRef: Bool = false) -> String? {
        guard let a = a as? JSONObject, let t = a["type"] as? String else { return "action must be an object with type" }
        switch t {
        case "shortcut":
            guard let keys = a["keys"] as? [Any], !keys.isEmpty, keys.allSatisfy({ $0 is String }) else { return "shortcut.keys must be a non-empty string array" }
            guard keymap.resolveShortcut(keys as! [String]) != nil else { return "shortcut.keys invalid: \(keys)" }
        case "launch":
            guard let b = a["bundle_id"] as? String, !b.isEmpty else { return "launch.bundle_id missing" }
        case "activate":
            let b = a["bundle_id"] as? String
            let p = jsonInt(a["pid"])
            guard (b != nil && !b!.isEmpty) || p != nil else { return "activate needs bundle_id or pid" }
        case "system":
            guard let op = a["op"] as? String, systemOps.contains(op) else { return "system.op invalid" }
        case "ref":
            guard allowRef else { return "ref not allowed in panel files" }
            guard a["id"] is String else { return "ref.id missing" }
        default:
            return "action type \(t) not allowed"
        }
        return nil
    }

    static func item(_ v: Any, keymap: Keymap, where w: String) throws -> PanelItem {
        guard let o = v as? JSONObject else { throw fail("\(w): item must be an object") }
        guard let id = o["id"] as? String, !id.isEmpty else { throw fail("\(w): item.id missing") }
        guard let label = o["label"] as? String else { throw fail("\(w) \(id): label missing") }
        guard o.keys.contains("icon") else { throw fail("\(w) \(id): icon missing") }
        let iconRaw = o["icon"]
        var icon: String? = nil
        if let s = iconRaw as? String { icon = s } else if !(iconRaw is NSNull) { throw fail("\(w) \(id): icon must be string or null") }
        if let e = checkAction(o["action"], keymap: keymap) { throw fail("\(w) \(id): \(e)") }
        return PanelItem(id: id, label: label, icon: icon, action: o["action"] as! JSONObject)
    }

    public static func validate(_ data: Data, keymap: Keymap) throws -> Panel {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? JSONObject else { throw fail("not a JSON object") }
        guard let id = o["id"] as? String, !id.isEmpty else { throw fail("id missing") }
        guard let title = o["title"] as? String else { throw fail("title missing") }
        guard let match = o["match"] as? JSONObject, let bids = match["bundle_ids"] as? [Any],
              bids.allSatisfy({ $0 is String }) else { throw fail("match.bundle_ids must be a string array") }
        guard let stripRaw = o["strip"] as? [Any] else { throw fail("strip must be an array") }
        guard stripRaw.count <= 8 else { throw fail("strip has \(stripRaw.count) items (max 8)") }
        guard let deck = o["deck"] as? JSONObject else { throw fail("deck missing") }
        guard let cols = jsonInt(deck["cols"]), let rows = jsonInt(deck["rows"]) else { throw fail("deck.cols/rows must be integers") }
        guard (1...4).contains(cols), (1...4).contains(rows) else { throw fail("deck.cols/rows must be 1-4") }
        guard let itemsRaw = deck["items"] as? [Any] else { throw fail("deck.items must be an array") }
        guard cols * rows >= itemsRaw.count else { throw fail("deck has \(itemsRaw.count) items but only \(cols)x\(rows) cells") }
        let strip = try stripRaw.map { try item($0, keymap: keymap, where: "strip") }
        let items = try itemsRaw.map { try item($0, keymap: keymap, where: "deck") }
        var seen = Set<String>()
        for it in strip + items {
            guard seen.insert(it.id).inserted else { throw fail("duplicate item id \(it.id)") }
        }
        return Panel(id: id, title: title, bundleIds: bids as! [String], strip: strip, cols: cols, rows: rows, items: items)
    }
}

/// 内置 + 用户面板。
public struct PanelLibrary {
    public var panels: [String: Panel] = [:]
    public var builtinDefault: Panel?
    public var rejected: [JSONObject] = []

    public init() {}

    static func jsonFiles(_ dir: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    public static func load(builtinDir: URL, userDir: URL, keymap: Keymap) -> PanelLibrary {
        var lib = PanelLibrary()
        for (dir, builtin) in [(builtinDir, true), (userDir, false)] {
            var ids = [String: String]()   // 同一目录内同 id：后读到的丢弃
            for f in jsonFiles(dir) {
                let name = (builtin ? "builtin/" : "user/") + f.lastPathComponent
                do {
                    let data = try Data(contentsOf: f)
                    var p = try PanelValidator.validate(data, keymap: keymap)
                    p.builtin = builtin
                    if let other = ids[p.id] {
                        throw PanelValidationError(reason: "duplicate panel id \(p.id) (also in \(other))")
                    }
                    ids[p.id] = f.lastPathComponent
                    if builtin && p.id == "default" { lib.builtinDefault = p }
                    lib.panels[p.id] = p
                } catch {
                    lib.rejected.append(["file": name, "reason": "\(error)"])
                    log("panels: rejected \(name): \(error)")
                }
            }
        }
        if lib.panels["default"] == nil, let d = lib.builtinDefault { lib.panels["default"] = d }
        return lib
    }

    /// 按前台 bundle 选面板：用户面板优先于内置（同 id 已覆盖），多个匹配取 id 字母序第一个。
    public func select(bundleId: String) -> Panel? {
        let matches = panels.values.filter { $0.id != "default" && $0.bundleIds.contains(bundleId) }
        let user = matches.filter { !$0.builtin }.sorted { $0.id < $1.id }
        let builtin = matches.filter { $0.builtin }.sorted { $0.id < $1.id }
        return user.first ?? builtin.first ?? panels["default"] ?? builtinDefault
    }

    public var loadedIds: [String] { panels.keys.sorted() }
}
