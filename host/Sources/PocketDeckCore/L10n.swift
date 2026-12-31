import Foundation

/// Host UI language. Source strings are English; `Resources/locales/<code>.json` maps each English string to its translation.
/// A missing entry shows the English string. The choice is stored in settings.json as `language` (protocol §18).
/// Read from the main thread (menus) and written on pdQueue, hence the lock.
public final class HostL10n: @unchecked Sendable {
    public static let shared = HostL10n()
    public static let english = "en"
    private let lock = NSLock()
    private var tables: [String: [String: String]] = [:]
    private var code = HostL10n.english

    public var language: String { lock.lock(); defer { lock.unlock() }; return code }

    public func load(dir: URL) {
        var out: [String: [String: String]] = [:]
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "json" {
            if let d = try? Data(contentsOf: f), let t = try? JSONDecoder().decode([String: String].self, from: d) {
                out[f.deletingPathExtension().lastPathComponent] = t
            }
        }
        lock.lock(); tables = out; lock.unlock()
    }

    /// false: no such language, nothing changed
    @discardableResult
    public func set(_ c: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard c == Self.english || tables[c] != nil else { return false }
        code = c
        return true
    }

    func text(_ s: String, _ args: [String]) -> String {
        lock.lock(); var r = tables[code]?[s] ?? s; lock.unlock()
        for (i, a) in args.enumerated() { r = r.replacingOccurrences(of: "{\(i)}", with: a) }
        return r
    }
}

/// `ht("Revoke “{0}”?", name)`
public func ht(_ s: String, _ args: String...) -> String { HostL10n.shared.text(s, args) }

extension PDHost {
    // MARK: on pdQueue

    func startLanguage() {
        HostL10n.shared.load(dir: config.resourcesDir.appendingPathComponent("locales"))
        if !HostL10n.shared.set(settings.extra["language"] as? String ?? HostL10n.english) { HostL10n.shared.set(HostL10n.english) }
    }

    /// Only the shell on this Mac may change it: a phone must not change the menus of the Mac.
    func handleLangSet(_ s: Session, _ o: JSONObject) throws {
        _ = try checkSeq(o)
        guard let c = o["lang"] as? String else { throw FieldError(field: "lang") }
        guard localShells().contains(where: { $0 === s }), c != HostL10n.shared.language, HostL10n.shared.set(c) else { return }
        settings.extra["language"] = c
        settings.save()
        log("language: \(c)")
        broadcastPatch(["strip": stripJSON(), "deck": deckJSON()])
    }
}
