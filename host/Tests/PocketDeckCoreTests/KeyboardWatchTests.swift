import XCTest
@testable import PocketDeckCore

final class KeyboardWatchTests: XCTestCase {
    func testShortNames() {
        for (id, want) in [("com.apple.keylayout.ABC", "ABC"), ("com.apple.keylayout.US", "English"), ("com.apple.inputmethod.SCIM.ITABC", "Pinyin"),
                           ("com.apple.inputmethod.SCIM.Shuangpin", "Shuangpin"), ("im.rime.inputmethod.Squirrel.Hans", "Pinyin"), ("x.y", "很长的名")] {
            XCTAssertEqual(InputSource.short(id: id, name: "很长的名字"), want, id)
        }
    }
    func testCycle() {
        XCTAssertEqual(InputSource.next(after: "a", in: ["a", "b"]), "b")
        XCTAssertEqual(InputSource.next(after: "b", in: ["a", "b"]), "a")
        XCTAssertEqual(InputSource.next(after: "zz", in: ["a", "b"]), "a")
        XCTAssertNil(InputSource.next(after: "a", in: ["a"])); XCTAssertNil(InputSource.next(after: nil, in: []))
    }
    func testTextFocus() {
        func t(_ r: String, _ sub: String = "", enabled: Bool? = nil, editable: Bool? = nil, writable: Bool = false) -> Bool {
            KeyboardWatch.isText(role: r, subrole: sub, enabled: enabled, editable: editable, writable: { writable })
        }
        XCTAssertTrue(t("AXTextField")); XCTAssertTrue(t("AXTextArea", enabled: true)); XCTAssertTrue(t("AXFoo", "AXSearchField"))
        XCTAssertFalse(t("AXTextField", enabled: false), "停用的框")
        XCTAssertFalse(t("AXButton", editable: true, writable: true)); XCTAssertFalse(t("AXWindow", writable: true))
        XCTAssertTrue(t("AXGroup", editable: true)); XCTAssertTrue(t("AXWebArea", writable: true)); XCTAssertFalse(t("AXWebArea"))
        XCTAssertFalse(t("AXList", writable: true))
    }
}
