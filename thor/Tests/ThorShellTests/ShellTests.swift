import AppKit
import DeckCore
import DeckUI
import XCTest
@testable import ThorShell

@MainActor
final class ShellTests: XCTestCase {
    // MARK: 选屏
    private func scr(_ id: UInt32, main: Bool = false, native: CGSize? = nil, has: Bool = false) -> ScreenInfo {
        ScreenInfo(id: id, uuid: "UU-\(id)", name: "屏\(id)", frame: .zero, scale: 1, native: native, has1240x1080: has, main: main)
    }

    func testPick() {
        let b = ScreenPick.bottom
        let top = scr(1, main: true, native: CGSize(width: 1920, height: 1080)), low = scr(2, native: b, has: true)
        let ext = scr(3, native: CGSize(width: 3840, height: 2160), has: true)
        XCTAssertEqual(ScreenPick.pick([top, ext, low], want: nil)?.id, 2)
        XCTAssertEqual(ScreenPick.pick([top, scr(4, has: true)], want: nil)?.id, 4, "没标原生模式时看有没有 1240×1080")
        XCTAssertNil(ScreenPick.pick([top, ext], want: nil), "有原生像素就以它为准")
        XCTAssertNil(ScreenPick.pick([], want: nil))
        for w in ["3", "uu-3", "屏3"] { XCTAssertEqual(ScreenPick.pick([top, ext, low], want: w)?.id, 3) }
        XCTAssertNil(ScreenPick.pick([top, low], want: "9"), "指定的屏不在，不改盖别的屏")
    }

    func testNeverCoversMain() {
        let only = scr(2, main: true, native: ScreenPick.bottom, has: true)
        XCTAssertNil(ScreenPick.pick([only], want: nil))
        XCTAssertNil(ScreenPick.pick([only], want: "2"))
    }

    func testZoomForThorModes() {
        XCTAssertEqual(DeckPanel.zoom(for: CGSize(width: 1240, height: 1080)), 2)
        XCTAssertEqual(DeckPanel.zoom(for: CGSize(width: 620, height: 540)), 1)
        for s in [CGSize(width: 1024, height: 892), CGSize(width: 800, height: 697)] {
            let z = DeckPanel.zoom(for: s)
            XCTAssertLessThanOrEqual(620 * z, s.width + 0.001); XCTAssertLessThanOrEqual(540 * z, s.height + 0.001)
            XCTAssertGreaterThan(620 * z, s.width - 2)
        }
    }

    // MARK: 面板
    func testPanelNeverTakesFocus() {
        for dev in [true, false] {
            let p = DeckPanel(dev: dev)
            XCTAssertFalse(p.canBecomeKey); XCTAssertFalse(p.canBecomeMain)
            XCTAssertTrue(p.styleMask.contains(.nonactivatingPanel)); XCTAssertFalse(p.hidesOnDeactivate)
        }
    }

    /// 调度中心打开时面板要让开，否则下屏的触摸被它拿走，看着像卡死
    func testPanelStepsAsideForMissionControl() {
        let b = DeckPanel(dev: false).collectionBehavior
        XCTAssertTrue(b.contains(.transient)); XCTAssertFalse(b.contains(.stationary))
        XCTAssertTrue(b.contains(.canJoinAllSpaces))
    }

    /// 换分辨率重新贴合：窗口等于整块屏，设置页还开着
    func testRefit() {
        let nav = ThorRoot.Nav(); nav.settings = true
        let p = DeckPanel(dev: false), store = DeckStore.demo()
        for s in [CGSize(width: 1240, height: 1080), CGSize(width: 800, height: 697)] {
            let f = CGRect(origin: CGPoint(x: -5000, y: -5000), size: s)
            p.fit(f, store: store, nav: nav)
            XCTAssertEqual(p.frame, f)
        }
        XCTAssertTrue(nav.settings)
    }

    // MARK: 在面板里点

    /// 事件只送进这个窗口（sendEvent），不经过系统。坐标是 620×540 的内容坐标，左上原点。
    private func click(_ p: DeckPanel, _ x: CGFloat, _ y: CGFloat) {
        let at = NSPoint(x: x * p.zoom, y: p.frame.height - y * p.zoom)
        func ev(_ t: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: t, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: p.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1)!
        }
        // 系统控件按下后自己转一圈等抬起，抬起要先排进队列
        NSApp.postEvent(ev(.leftMouseUp), atStart: false)
        p.sendEvent(ev(.leftMouseDown))
        while let e = NSApp.nextEvent(matching: .any, until: Date() + 0.15, inMode: .default, dequeue: true) { NSApp.sendEvent(e) }
    }

    /// 页签、打开设置、切动效档位、关闭设置都点得动，且从头到尾不拿焦点
    func testTabsAndSettingsByClick() {
        _ = NSApplication.shared
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let store = DeckStore.demo(), nav = ThorRoot.Nav(), saved = store.motion
        defer { store.motion = saved }
        store.motion = .preset(.calm)
        let p = Shots.panel(zoom: 2, screenScale: 1, store: store, nav: nav)
        defer { p.close() }
        for (i, page) in Page.allCases.enumerated().reversed() {
            click(p, 34, 6 + 4 + 29 + 60 * CGFloat(i))
            XCTAssertEqual(store.page, page)
        }
        click(p, 34, 534 - 4 - 29)
        XCTAssertTrue(nav.settings, "点连接状态打开设置")
        click(p, 620 - 12 - 36, 12 + 22)
        XCTAssertFalse(nav.settings, "点「完成」关闭")
        click(p, 34, 534 - 4 - 29); click(p, 34, 39)
        XCTAssertFalse(nav.settings, "点页签也关闭")
        // 键盘页点一个键：按下、抬起各一次
        store.page = .keyboard
        RunLoop.main.run(until: Date() + 0.5)
        click(p, 62 + 6 + 8 + 24, 534 - 8 - 73 - 5 - 46 - 5 - 46 - 5 - 23)
        XCTAssertEqual(store.demoLog.suffix(2), ["down q", "up q"])
        XCTAssertFalse(p.isKeyWindow); XCTAssertFalse(NSApp.isActive)
        XCTAssertEqual(NSWorkspace.shared.frontmostApplication?.processIdentifier, front)
    }

    /// 设置页里的系统控件（分段、滑块）在非 key 面板里也收得到点击
    func testSettingsControlsByClick() throws {
        _ = NSApplication.shared
        let store = DeckStore.demo(), nav = ThorRoot.Nav(), saved = store.motion, sens = store.sensitivity
        defer { store.motion = saved; store.sensitivity = sens }
        store.motion = .preset(.calm); store.sensitivity = 1
        nav.settings = true
        let p = Shots.panel(zoom: 2, screenScale: 1, store: store, nav: nav)
        defer { p.close() }
        func all<T: NSView>(_ v: NSView, _ t: T.Type) -> [T] { (v as? T).map { [$0] } ?? v.subviews.flatMap { all($0, t) } }
        let root = try XCTUnwrap(p.contentView)
        // 滚到底，让「触控板」「动效」两节露出来
        let sv = try XCTUnwrap(all(root, NSScrollView.self).first)
        let doc = try XCTUnwrap(sv.documentView)
        doc.scroll(NSPoint(x: 0, y: doc.isFlipped ? doc.bounds.height : 0))
        RunLoop.main.run(until: Date() + 0.5)
        func hit(_ v: NSView, _ fx: CGFloat) {
            let q = v.convert(NSPoint(x: v.bounds.width * fx, y: v.bounds.midY), to: nil)
            click(p, q.x / p.zoom, (p.frame.height - q.y) / p.zoom)
        }
        hit(try XCTUnwrap(all(root, NSSegmentedControl.self).first), 0.9)
        XCTAssertEqual(store.motion.tier, .wild)
        hit(try XCTUnwrap(all(root, NSSlider.self).first), 0.9)
        XCTAssertGreaterThan(store.sensitivity, 1.5)
    }

    /// 没授权辅助功能：设置页有「去授权」，点了会去请 Host 弹提示；授权后按钮消失
    func testAskForAccessByClick() {
        _ = NSApplication.shared
        for granted in [false, true] {
            let store = DeckStore.demo(), nav = ThorRoot.Nav()
            var asked = 0
            store.requestAccess = { asked += 1 }
            store.demoSetAccess(granted); nav.settings = true
            let p = Shots.panel(zoom: 2, screenScale: 1, store: store, nav: nav)
            defer { p.close() }
            // 第一节的范围里从上往下点，按钮高 44，一定会点到
            for y in stride(from: CGFloat(100), to: 300, by: 20) { click(p, 330, y) }
            if granted { XCTAssertEqual(asked, 0) } else { XCTAssertGreaterThan(asked, 0) }
        }
    }

    // MARK: 体检用的状态
    func testState() throws {
        let top = ScreenInfo(id: 1, uuid: "A", name: "上", frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), scale: 1, native: nil, has1240x1080: false, main: true)
        let low = ScreenInfo(id: 2, uuid: "B", name: "下", frame: CGRect(x: 340, y: -1080, width: 1240, height: 1080), scale: 1, native: nil, has1240x1080: true, main: false)
        let o = ShellState.json(conn: .connected, ax: false, panel: low.frame, screens: [top, low], pid: 7)
        XCTAssertEqual(o["display"] as? String, "下 id=2 B")
        XCTAssertEqual(o["display_main"] as? Bool, false); XCTAssertEqual(o["covers"] as? Bool, true)
        XCTAssertEqual(o["panel"] as? [Int], [340, -1080, 1240, 1080]); XCTAssertEqual(o["conn"] as? String, "connected")
        let small = ShellState.json(conn: .connected, ax: true, panel: CGRect(x: 400, y: -1000, width: 620, height: 540), screens: [top, low])
        XCTAssertEqual(small["covers"] as? Bool, false)
        let none = ShellState.json(conn: .failed(reason: "x"), ax: true, panel: nil, screens: [top])
        XCTAssertNil(none["panel"]); XCTAssertNil(none["display"]); XCTAssertNil(none["hidden"])
        let hid = ShellState.json(conn: .connected, ax: true, panel: nil, screens: [top, low], hidden: true)
        XCTAssertEqual(hid["hidden"] as? Bool, true); XCTAssertNil(hid["panel"])
        XCTAssertTrue(JSONSerialization.isValidJSONObject(o))
    }

    // MARK: 1x 屏上的清晰度

    /// 1x 屏放大 2 倍，跟「同样内容在 2x 屏上不放大」逐像素比：都是 1240×1080 像素，应当几乎一样。
    /// 对照组关掉倍率修正（先按 1x 画再拉伸），差别要明显大。
    func testTextIsSharpAt1x() throws {
        guard NSScreen.main?.backingScaleFactor == 2 else { throw XCTSkip("参考图要 2x 屏") }
        for monitor in [false, true] { try sharp(monitor) }
    }
    private func sharp(_ monitor: Bool) throws {
        let ref = try gray(monitor, zoom: 1, screenScale: 2, nominal: false)
        let sharp = try gray(monitor, zoom: 2, screenScale: 1, nominal: true)
        let stretched = try gray(monitor, zoom: 2, screenScale: 0.5, nominal: true)      // 0.5 × 2 = 1：文字按 1x 画
        // 差为 0 也可能是两张都没画出来：先确认图里有东西
        for (n, i) in [("参考", ref), ("修正后", sharp), ("拉伸", stretched)] {
            XCTAssertGreaterThan(i.filter { $0 > 100 }.count, 5000, "\(n) 是空的")
        }
        let a = diff(ref, sharp), b = diff(ref, stretched)
        print("SHARP \(monitor ? "监视" : "键盘") 与 2x 参考的平均差：修正后 \(a)，拉伸 \(b)；亮像素 \([ref, sharp, stretched].map { i in i.filter { $0 > 100 }.count })")
        XCTAssertLessThan(a * 3, b)
    }

    private func gray(_ monitor: Bool, zoom: CGFloat, screenScale: CGFloat, nominal: Bool) throws -> [UInt8] {
        let store = DeckStore.demo(); store.page = monitor ? .system : .keyboard; store.monitorOpen = monitor
        let w = Shots.panel(zoom: zoom, screenScale: screenScale, store: store, nav: ThorRoot.Nav())
        defer { w.close() }
        let i = try XCTUnwrap(Shots.image(of: w, nominal: nominal))
        XCTAssertEqual(i.width, 1240); XCTAssertEqual(i.height, 1080)
        var px = [UInt8](repeating: 0, count: 1240 * 1080)
        let c = try XCTUnwrap(CGContext(data: &px, width: 1240, height: 1080, bitsPerComponent: 8, bytesPerRow: 1240,
                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        c.draw(i, in: CGRect(x: 0, y: 0, width: 1240, height: 1080))
        return px
    }
    private func diff(_ a: [UInt8], _ b: [UInt8]) -> Double {
        zip(a, b).reduce(0.0) { $0 + Double(abs(Int($1.0) - Int($1.1))) } / Double(a.count)
    }
}
