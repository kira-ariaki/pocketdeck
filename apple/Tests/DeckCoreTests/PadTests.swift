import XCTest
@testable import DeckCore

@MainActor
final class PadTests: XCTestCase {
    func testPadMessages() {
        let r = Rig(); r.pairAndWelcome()
        XCTAssertNil(r.store.pad)
        r.ws.recv(["type": "pad", "desktop": false, "layout": "label", "refused": false])
        XCTAssertEqual(r.store.pad, PadInfo(desktop: false, byPosition: false))
        r.store.setPad(byPosition: true)
        XCTAssertEqual(r.inputs("pad.set").last?["layout"] as? String, "position")
        XCTAssertNil(r.inputs("pad.set").last?["desktop"])
        r.ws.recv(["type": "pad", "desktop": false, "layout": "label", "refused": true])
        XCTAssertEqual(r.store.notice?.isError, true)
    }
    func testKeyboardButtonGoesThereAndBack() {
        let r = Rig(); r.pairAndWelcome()
        r.store.page = .apps
        r.ws.recv(["type": "deck.page", "page": "keyboard"]); XCTAssertEqual(r.store.page, .keyboard)
        r.ws.recv(["type": "deck.page", "page": "keyboard"]); XCTAssertEqual(r.store.page, .apps)
    }
}
