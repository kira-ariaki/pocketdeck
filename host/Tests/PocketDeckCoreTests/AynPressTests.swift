import XCTest
@testable import PocketDeckCore

final class AynPressTests: XCTestCase {
    func testShort() {
        var p = AynPress()
        XCTAssertEqual(p.down(at: 10), .arm(1))
        XCTAssertEqual(p.up(at: 10.2), .short)
        XCTAssertEqual(p.timeout(1), .none, "松手后到时的定时器不算")
        XCTAssertEqual(p.up(at: 10.3), .none)
    }

    func testLongFiresOnceWhileHeld() {
        var p = AynPress()
        _ = p.down(at: 0)
        XCTAssertEqual(p.timeout(1), .long)
        XCTAssertEqual(p.timeout(1), .none)
        XCTAssertEqual(p.up(at: 0.9), .none, "长按松手不再触发短按")
    }

    func testLateTimer() {
        var p = AynPress()
        _ = p.down(at: 0)
        XCTAssertEqual(p.up(at: 0.6), .long)
        XCTAssertEqual(p.timeout(1), .none)
    }

    func testOldTimerDoesNotHitNextPress() {
        var p = AynPress()
        _ = p.down(at: 0); _ = p.up(at: 0.1)
        XCTAssertEqual(p.down(at: 0.3), .arm(2))
        XCTAssertEqual(p.timeout(1), .none)
        XCTAssertEqual(p.up(at: 0.4), .short)
    }

    func testRepeatIgnoredAndLostReleaseRecovers() {
        var p = AynPress()
        _ = p.down(at: 0)
        XCTAssertEqual(p.down(at: 0.2), .none)
        XCTAssertEqual(p.timeout(1), .long)
        XCTAssertEqual(p.down(at: 5), .arm(2), "抬起丢了，下一次按下照常")
        XCTAssertEqual(p.up(at: 5.1), .short)
    }
}
