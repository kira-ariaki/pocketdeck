import XCTest
@testable import DeckCore

@MainActor final class SwipePerfTests: XCTestCase {
    func testSwipeDirections() {
        func a(_ h: Bool, _ p: Double) -> Action? { DeckStoreImpl.swipeAction(horizontal: h, progress: p)?.0 }
        XCTAssertEqual(a(true, 0.3), .shortcut(keys: ["ctrl", "right"]), "左扫去右边的桌面")
        XCTAssertEqual(a(true, -0.3), .shortcut(keys: ["ctrl", "left"]))
        XCTAssertEqual(a(false, 0.3), .system(op: "mission_control"))
        XCTAssertEqual(a(false, -0.3), .system(op: "app_expose"))
        XCTAssertNil(a(true, 0.1)); XCTAssertNil(a(false, 0), "取消的不算")
    }
    private func swipeUp(_ r: Rig, cancelled: Bool) {
        for i in 0..<3 { r.store.touchDown(id: i, x: 100 + Double(i) * 50, y: 300, t: 1) }
        for s in 1...6 {
            let t = 1 + Double(s) * 0.016
            for i in 0..<3 { r.store.touchMove(id: i, x: 100 + Double(i) * 50, y: 300 - Double(s) * 20, t: t) }
            r.store.tick(t: t)
        }
        for i in 0..<3 { r.store.touchUp(id: i, t: 1.12, cancelled: cancelled) }
    }
    func testThreeFingersReachTheHostOnce() {
        let r = Rig(); r.pairAndWelcome()
        swipeUp(r, cancelled: false)
        let sent = r.inputs("action.invoke")
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual((sent.first?["action"] as? [String: Any])?["op"] as? String, "mission_control")
    }
    /// Thor 下屏：macOS 自己认三指手势，这里一次都不能再发
    func testThorLeavesSwipesToMacOS() {
        let r = Rig(platform: "macos"); r.pairAndWelcome()
        swipeUp(r, cancelled: false)
        XCTAssertEqual(r.inputs("action.invoke").count, 0)
        XCTAssertEqual(r.inputs("input.pointer").count, 0, "三指滑动不能漏出光标移动、滚动或点击")
    }
    func testCancelledSwipeSendsNothing() {
        let r = Rig(); r.pairAndWelcome()
        swipeUp(r, cancelled: true)
        XCTAssertEqual(r.inputs("action.invoke").count, 0)
    }
    func testSlowTapClicksOnlyWithTheLongerLimit() {
        for (limit, want) in [(GestureParams.tapMs, 0), (GestureParams.longPressMs, 2)] {
            let d = TrackpadDriver(); var sent = 0
            d.tapMs = limit; d.send = { _ in sent += 1 }
            d.down(id: 1, x: 50, y: 50, t: 1); d.up(id: 1, t: 1.32, cancelled: false)
            XCTAssertEqual(sent, want)
        }
    }
    func testPerf() {
        let r = Rig(); r.pairAndWelcome()
        XCTAssertNil(r.store.perf)
        r.ws.recv(["type": "perf", "mode": "balanced", "failed": false]); XCTAssertEqual(r.store.perf, .balanced)
        r.store.setPerf(.quiet)
        XCTAssertEqual(r.inputs("perf.set").last?["mode"] as? String, "quiet")
        XCTAssertEqual(r.store.perf, .balanced, "等 Host 确认才变")
        r.ws.recv(["type": "perf", "mode": "balanced", "failed": true]); XCTAssertEqual(r.store.notice?.isError, true)
    }
}
