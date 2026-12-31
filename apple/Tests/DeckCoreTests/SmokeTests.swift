import XCTest
@testable import DeckCore

@MainActor
final class SmokeTests: XCTestCase {
    func testDemoStore() {
        let s = DeckStore.demo()
        XCTAssertEqual(s.deck?.items.count, 9)
        s.demoSwitchContext()
        XCTAssertEqual(s.context?.bundleID, "com.apple.Safari")
    }
    func testKeycodesBundled() throws {
        let u = try XCTUnwrap(Bundle.module.url(forResource: "keycodes", withExtension: "json"))
        XCTAssertGreaterThan(try Data(contentsOf: u).count, 500)
    }
}
