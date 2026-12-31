import XCTest
@testable import DeckCore

@MainActor
final class L10nTests: XCTestCase {
    func testDefaultsToEnglishAndIgnoresUnknown() {
        XCTAssertEqual(L10n(saved: nil).language, "en")
        XCTAssertEqual(L10n(saved: "xx").language, "en")
        XCTAssertEqual(L10n(saved: "zh-Hans").language, "zh-Hans")
        XCTAssertEqual(L10n(saved: nil).available.map(\.code), ["en", "zh-Hans"])
        XCTAssertEqual(L10n(saved: "zh-Hans").text("Connected to {0}", ["Mac"]), "已连接 Mac")
        XCTAssertEqual(L10n(saved: "zh-Hans").text("not in the table", []), "not in the table")
    }

    func testChoiceReachesTheHostAlsoAfterReconnect() {
        let before = L10n.shared.language
        defer { L10n.shared.set(before) }
        L10n.shared.set("en")
        let r = Rig()
        r.store.setLanguage("zh-Hans")          // offline: kept for the next welcome
        r.pairAndWelcome()
        XCTAssertEqual(r.inputs("lang.set").map { $0["lang"] as? String }, ["zh-Hans"])
        r.store.setLanguage("en")
        XCTAssertEqual(r.inputs("lang.set").map { $0["lang"] as? String }, ["zh-Hans", "en"])
    }
}
