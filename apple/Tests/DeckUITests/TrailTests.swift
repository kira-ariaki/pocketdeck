import XCTest
import DeckCore
@testable import DeckUI

/// 划痕：开关、淡出后停帧、法线（接缝不重叠的前提）、旧设置能读
@MainActor final class TrailTests: XCTestCase {
    func testOffDrawsNothing() {
        let m = TrailModel(); m.life = 0
        m.down(1, .zero); m.move(1, CGPoint(x: 50, y: 0))
        XCTAssertFalse(m.alive, "动效关时不该起 TimelineView")
        XCTAssertTrue(m.snapshot(now: 1e9).isEmpty)
    }

    func testTrailFadesAndSleeps() async throws {
        let m = TrailModel(); m.life = 0.1
        m.down(1, .zero)
        for i in 1...10 { m.move(1, CGPoint(x: Double(i) * 10, y: 0)) }
        XCTAssertTrue(m.alive)
        XCTAssertEqual(m.snapshot(now: m.now).first?.pts.count, 11)
        // 按住不动超过 life：尾巴淡完，只剩圆点那一个点
        XCTAssertEqual(m.snapshot(now: m.now + 0.2).first?.pts.count, 1)
        m.up(1)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertFalse(m.alive, "抬手淡完后要停帧，不然 TimelineView 一直按屏幕刷新率重画")
    }

    func testTinyMovesIgnored() {
        let m = TrailModel(); m.life = 1
        m.down(1, .zero)
        for _ in 0..<50 { m.move(1, CGPoint(x: 0.3, y: 0.3)) }
        XCTAssertEqual(m.snapshot(now: m.now).first?.pts.count, 1, "<1pt 的抖动不入点")
    }

    func testNormals() {
        let straight = TrailCanvas.normals([.zero, CGPoint(x: 10, y: 0), CGPoint(x: 20, y: 0)])
        for n in straight { XCTAssertEqual(n.dx, 0, accuracy: 1e-9); XCTAssertEqual(abs(n.dy), 1, accuracy: 1e-9) }
        // 直角拐弯：斜接长度 √2，上限 2
        let corner = TrailCanvas.normals([.zero, CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10)])
        XCTAssertEqual(hypot(corner[1].dx, corner[1].dy), 2.squareRoot(), accuracy: 1e-9)
        // 急转弯（夹角约 6°）：不封顶的斜接长度约 20，封顶 2，不炸尖角
        let sharp = TrailCanvas.normals([.zero, CGPoint(x: 10, y: 0), CGPoint(x: 0, y: 1)])
        XCTAssertEqual(hypot(sharp[1].dx, sharp[1].dy), 2, accuracy: 1e-6)
        // 原路折返：两侧法线抵消，退回用前一段的法线
        let back = TrailCanvas.normals([.zero, CGPoint(x: 10, y: 0), .zero])
        XCTAssertEqual(hypot(back[1].dx, back[1].dy), 1, accuracy: 1e-9)
    }

    func testOldSettingsDecode() throws {
        let old = #"{"tier":"bold","springResponse":0.4,"keyPressScale":0.96,"haptics":0.7}"#
        let m = try JSONDecoder().decode(MotionSettings.self, from: Data(old.utf8))
        XCTAssertEqual(m.haptics, 0.7)
        XCTAssertEqual(m.trailLife, MotionSettings().trailLife)
        let back = try JSONDecoder().decode(MotionSettings.self, from: JSONEncoder().encode(m))
        XCTAssertEqual(back, m)
    }

    func testTierOffKillsTrail() {
        XCTAssertFalse(MotionSettings.preset(.off).trailOn)
        XCTAssertTrue(MotionSettings.preset(.bold).trailOn)
        XCTAssertGreaterThan(MotionSettings.preset(.wild).trailLife, MotionSettings.preset(.calm).trailLife)
    }
}
