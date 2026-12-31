import XCTest
import CoreGraphics
@testable import PocketDeckCore

final class PointerFenceTests: XCTestCase {
    let top = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    /// 下屏在上屏的下、右、左
    let layouts: [(String, CGRect)] = [("下", CGRect(x: 340, y: 1080, width: 1240, height: 1080)),
                                       ("右", CGRect(x: 1920, y: 0, width: 1240, height: 1080)),
                                       ("左", CGRect(x: -1240, y: 0, width: 1240, height: 1080))]

    func testNeverEntersExcluded() {
        for (name, low) in layouts {
            var f = PointerFence()
            var p = CGPoint(x: 960, y: 540)
            for (dx, dy) in [(0.0, 700.0), (0, 5000), (3000, 0), (-6000, 0), (900, 900), (0, 40), (-40, 0), (40, 0)] {
                p = f.target(from: p, dx: dx, dy: dy, screens: [top, low], excluded: low)
                XCTAssertTrue(top.contains(p), "\(name) \(dx),\(dy) → \(p)")
                XCTAssertFalse(low.contains(p), name)
            }
        }
    }

    func testStopsAtSharedEdge() {
        let start = CGPoint(x: 960, y: 540)
        let want = [CGPoint(x: 960, y: 1079), CGPoint(x: 1919, y: 540), CGPoint(x: 0, y: 540)]
        for (i, d) in [(0.0, 800.0), (1500.0, 0.0), (-1500.0, 0.0)].enumerated() {
            var f = PointerFence()
            XCTAssertEqual(f.target(from: start, dx: d.0, dy: d.1, screens: [top, layouts[i].1], excluded: layouts[i].1), want[i])
            // 对照：不排除时同样的移动会进下屏
            var g = PointerFence()
            XCTAssertTrue(layouts[i].1.contains(g.target(from: start, dx: d.0, dy: d.1, screens: [top, layouts[i].1], excluded: nil)))
        }
    }

    func testResumesFromLastTopPosition() {
        for (name, low) in layouts {
            var f = PointerFence()
            let a = f.target(from: CGPoint(x: 500, y: 400), dx: 10, dy: 5, screens: [top, low], excluded: low)
            XCTAssertEqual(a, CGPoint(x: 510, y: 405))
            let touched = CGPoint(x: low.midX, y: low.midY)      // 触摸把光标带到下屏
            XCTAssertEqual(f.target(from: touched, dx: 3, dy: -2, screens: [top, low], excluded: low), CGPoint(x: 513, y: 403), name)
            // 真鼠标在上屏动过：以新位置为准；在下屏时不记
            f.observe(CGPoint(x: 100, y: 100), screens: [top, low], excluded: low)
            f.observe(touched, screens: [top, low], excluded: low)
            XCTAssertEqual(f.target(from: touched, screens: [top, low], excluded: low), CGPoint(x: 100, y: 100), name)
            // 从没见过上屏位置：取最近的边，仍在上屏
            var g = PointerFence()
            XCTAssertTrue(top.contains(g.target(from: touched, dx: 1, dy: 1, screens: [top, low], excluded: low)), name)
        }
    }

    func testOnlyExcludedScreenLeft() {
        let low = CGRect(x: 0, y: 0, width: 1240, height: 1080)
        var f = PointerFence()
        XCTAssertEqual(f.target(from: CGPoint(x: 600, y: 500), dx: 20, dy: 30, screens: [low], excluded: low), CGPoint(x: 620, y: 530))
        XCTAssertEqual(f.target(from: CGPoint(x: 600, y: 500), dx: 9000, dy: 0, screens: [low], excluded: low), CGPoint(x: 1239, y: 500))
    }

    func testDisplayMatch() {
        let d = DisplayInfo(id: 5, uuid: "AB-CD", bounds: .zero, main: false)
        XCTAssertTrue(d.matches("ab-cd")); XCTAssertTrue(d.matches("5"))
        XCTAssertFalse(d.matches("55")); XCTAssertFalse(d.matches(""))
        XCTAssertFalse(DisplayInfo(id: 5, uuid: "", bounds: .zero, main: false).matches(""))
    }

    // MARK: PostInjector 实际发出的事件（发送口换成收集，不进系统）

    private func injector(low: CGRect, at p: CGPoint, exclude: String?) -> (PostInjector, () -> [CGEvent]) {
        let inj = PostInjector()
        var out: [CGEvent] = [], cur = p
        let ds = [DisplayInfo(id: 1, uuid: "TOP", bounds: top, main: true), DisplayInfo(id: 2, uuid: "LOW", bounds: low, main: false)]
        inj.displays = { ds }
        inj.cursor = { cur }
        inj.post = { e in out.append(e); if e.type != .scrollWheel, e.type.rawValue != 29 { cur = e.location } }
        inj.exclude = exclude
        return (inj, { out })
    }

    func testClickAndScrollLandOnTop() {
        for (name, low) in layouts {
            let touched = CGPoint(x: low.midX, y: low.midY)
            do {
                let (inj, out) = injector(low: low, at: touched, exclude: "low")
                inj.button("left", down: true, clicks: 1); inj.button("left", down: false, clicks: 1)
                XCTAssertEqual(out().map(\.type), [.leftMouseDown, .leftMouseUp], name)
                for e in out() { XCTAssertTrue(top.contains(e.location), "\(name) \(e.location)") }
            }
            do {
                let (inj, out) = injector(low: low, at: touched, exclude: "2")
                inj.scroll(dx: 0, dy: -20, phase: "b")
                XCTAssertEqual(out().map(\.type), [.mouseMoved, .scrollWheel], "\(name)：先挪回上屏再滚")
                XCTAssertTrue(top.contains(out()[0].location), name)
                inj.scroll(dx: 0, dy: -20, phase: "c")
                XCTAssertEqual(out().count, 3, "已经在上屏，不再补移动")
            }
        }
    }

    /// 没启用时跟原来一样：照光标位置点，滚动不补移动，移动能进下屏
    func testDisabledIsUnchanged() {
        let low = layouts[0].1, touched = CGPoint(x: low.midX, y: low.midY)
        let (inj, out) = injector(low: low, at: touched, exclude: nil)
        inj.button("right", down: true, clicks: 1)
        inj.scroll(dx: 0, dy: 5, phase: nil)
        inj.move(dx: 7, dy: 8, drag: nil)
        XCTAssertEqual(out().map(\.type), [.rightMouseDown, .scrollWheel, .mouseMoved])
        XCTAssertEqual(out()[0].location, touched)
        XCTAssertEqual(out()[2].location, CGPoint(x: touched.x + 7, y: touched.y + 8))
    }

    func testConfigAndControl() {
        XCTAssertNil(Config.fromEnvironment([:]).pointerExclude)
        XCTAssertEqual(Config.fromEnvironment(["PD_POINTER_EXCLUDE": "LOW"]).pointerExclude, "LOW")
        let h = PDHost(config: .fromEnvironment(["PD_INJECTOR": "record", "PD_DATA_DIR": "/tmp/pd-fence-none"]))
        XCTAssertTrue(h.handleControl(["cmd": "pointer.exclude"])["display"] is NSNull, "默认不启用")
        XCTAssertEqual(h.handleControl(["cmd": "pointer.exclude", "display": "LOW"])["display"] as? String, "LOW")
        XCTAssertEqual(h.postInjector.exclude, "LOW")
        XCTAssertEqual(h.handleControl(["cmd": "pointer.exclude", "display": 3])["error"] as? String, "bad_args")
        XCTAssertEqual(h.pointerExclude, "LOW")
        XCTAssertTrue(h.handleControl(["cmd": "pointer.exclude", "display": NSNull()])["display"] is NSNull)
        XCTAssertNil(h.postInjector.exclude)
    }
}
