import XCTest
@testable import PocketDeckCore

final class L10nTests: XCTestCase {
    private let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func testEnglishByDefaultThenChinese() throws {
        let l = HostL10n.shared
        XCTAssertEqual(l.language, "en")
        XCTAssertEqual(ht("Quit"), "Quit")
        l.load(dir: repo.appendingPathComponent("host/locales"))
        defer { l.set("en") }
        XCTAssertFalse(l.set("xx"), "unknown language changes nothing")
        XCTAssertEqual(l.language, "en")
        XCTAssertTrue(l.set("zh-Hans"))
        XCTAssertEqual(ht("Quit"), "退出")
        XCTAssertEqual(ht("Revoke “{0}”?", "Pad"), "撤销「Pad」？")
        XCTAssertEqual(ht("not in the table"), "not in the table")
        XCTAssertEqual(deviceSeenText(online: false, lastSeenMs: 1_000_000_000_000 - 5 * 60_000, nowMs: 1_000_000_000_000), "5 分钟前在线")
    }

    func testBuiltinPanelsFollowLanguageUserPanelsDoNot() throws {
        let l = HostL10n.shared
        l.load(dir: repo.appendingPathComponent("host/locales"))
        defer { l.set("en") }
        let km = try Keymap.load(repo.appendingPathComponent("protocol/keycodes.json"))
        var p = try PanelValidator.validate(Data(contentsOf: repo.appendingPathComponent("panels/browser.json")), keymap: km)
        XCTAssertEqual(p.deckJSON["title"] as? String, "Browser")
        l.set("zh-Hans")
        XCTAssertEqual(p.deckJSON["title"] as? String, "浏览器")
        XCTAssertEqual(p.stripJSON.first?["label"] as? String, "后退")
        p.builtin = false
        XCTAssertEqual(p.deckJSON["title"] as? String, "Browser")
        XCTAssertEqual(p.stripJSON.first?["label"] as? String, "Back")
    }
}
