import XCTest
@testable import PocketDeckCore

/// PostInjector 只做编译检查：确认它满足 Injector 协议、能被构造，但不调用任何会发系统事件的方法。
final class InjectorCompileTests: XCTestCase {
    func testPostInjectorConformsWithoutPosting() {
        let make: () -> Injector = { PostInjector() }
        _ = make          // 不调用，避免任何 CGEvent 发出
        let rec: Injector = RecordInjector()
        rec.key(code: 0, down: true, mods: ["cmd"], rep: false)
        XCTAssertNil(rec.system("volume_up"))
        XCTAssertEqual(PostInjector.nxKeys["volume_up"], 0)
        XCTAssertEqual(PostInjector.nxKeys["play_pause"], 16)
        XCTAssertTrue(PostInjector.flags(["cmd", "shift"]).contains(.maskCommand))
    }

    func testEventLogRing() {
        var l = EventLog(capacity: 3)
        for i in 0..<5 { l.append(device: "d", kind: "text", fields: ["s": "\(i)"]) }
        let (all, next) = l.since(0)
        XCTAssertEqual(all.map { $0["n"] as! Int }, [3, 4, 5])
        XCTAssertEqual(next, 6)
        XCTAssertEqual(l.since(5).0.count, 1)
        XCTAssertEqual(l.since(6).0.count, 0)
    }
}
