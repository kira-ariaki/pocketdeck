import Foundation
import Observation

/// UI language. Source strings are English; `Resources/locales/<code>.json` maps each English string to its translation.
/// A missing entry shows the English string. To add a language, add one file; its `_name` entry is what Settings shows.
@Observable
public final class L10n: @unchecked Sendable {
    public static let shared = L10n()
    public static let english = "en"
    static let key = "pd.language"

    /// Reading this inside a SwiftUI body (through `tr`) makes the view follow a language change.
    public private(set) var language: String
    @ObservationIgnored private let tables: [String: [String: String]]

    /// English first, then the languages that have a file.
    public var available: [(code: String, name: String)] {
        [(Self.english, "English")] + tables.keys.sorted().map { ($0, tables[$0]?["_name"] ?? $0) }
    }

    init(tables: [String: [String: String]] = L10n.load(), saved: String? = UserDefaults.standard.string(forKey: L10n.key)) {
        self.tables = tables
        language = saved.flatMap { tables[$0] == nil ? nil : $0 } ?? Self.english
    }

    public func set(_ code: String) {
        guard code != language, code == Self.english || tables[code] != nil else { return }
        language = code
        UserDefaults.standard.set(code, forKey: Self.key)
    }

    static func load() -> [String: [String: String]] {
        guard let dir = Bundle.module.url(forResource: "locales", withExtension: nil),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [:] }
        var out: [String: [String: String]] = [:]
        for f in files where f.pathExtension == "json" {
            if let d = try? Data(contentsOf: f), let t = try? JSONDecoder().decode([String: String].self, from: d) {
                out[f.deletingPathExtension().lastPathComponent] = t
            }
        }
        return out
    }

    func text(_ s: String, _ args: [String]) -> String {
        var r = tables[language]?[s] ?? s
        for (i, a) in args.enumerated() { r = r.replacingOccurrences(of: "{\(i)}", with: a) }
        return r
    }
}

/// `tr("Connected to {0}", name)`
public func tr(_ s: String, _ args: String...) -> String { L10n.shared.text(s, args) }
