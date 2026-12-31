import XCTest
@testable import DeckUI

/// 直接调生产布局函数（DeckLayout / KeyboardLayout），测的就是屏幕上的键。
final class DeckLayoutTests: XCTestCase {
    // PD-dev, iOS 27.2（12-14 实测）：系统 TabView 给每页的尺寸（已让出侧边竖条/横条），来自 demo 模式的 Documents/layout.log
    func testOuterPortrait() {
        check("ov", Sizes.ov.width, Sizes.ov.height, mac: false)
        XCTAssertNotNil(KeyboardLayout(DeckLayout(size: Sizes.ov), symbols: false).pad, "外屏竖拿键盘上方应有触控板")
    }
    func testOuterLandscape() { check("oh", Sizes.oh.width, Sizes.oh.height, mac: false) }
    func testInnerPortrait() { check("iv", Sizes.iv.width, Sizes.iv.height, mac: true) }
    func testInnerLandscape() { check("ih", Sizes.ih.width, Sizes.ih.height, mac: true) }

    #if os(macOS)
    /// Thor 下屏：620×540 去掉侧栏后的页面，没有输入框，省下的高度给触控板
    func testThorPage() throws {
        XCTAssertEqual(ThorMetrics.page, CGSize(width: 558, height: 540))
        XCTAssertGreaterThanOrEqual(min(ThorMetrics.tab.width, ThorMetrics.tab.height), 44)
        // 5 个页签 + 连接状态放得进侧栏
        XCTAssertLessThanOrEqual(ThorMetrics.tab.height * 6 + 2 * 6 + 8, ThorMetrics.canvas.height - 2 * ThorMetrics.margin)
        check("thor", 558, 540, mac: false, input: false)
        let layout = DeckLayout(size: ThorMetrics.page)
        let without = try XCTUnwrap(KeyboardLayout(layout, symbols: false, input: false).pad)
        let with = KeyboardLayout(layout, symbols: false).pad
        XCTAssertGreaterThanOrEqual(without.height, (with?.height ?? 0) + 59)
        XCTAssertGreaterThanOrEqual(without.height, 170)
    }
    #endif

    /// 每个上滑符号都打得出来，且字母键给的跟数字行不重样
    func testFlickSymbols() {
        let all = "abcdefghijklmnopqrstuvwxyz".map { Legends.flick(String($0)) }
        XCTAssertFalse(all.contains(nil)); XCTAssertEqual(Set(all).count, 26)
        XCTAssertEqual(Legends.flick("1"), "!"); XCTAssertEqual(Legends.flick("p"), ">"); XCTAssertNil(Legends.flick("enter"))
    }

    func testBreakpoints() {
        check("short", 560, 420, mac: false)
        check("wide-low", 820, 420, mac: true)
        check("edge", 652, 500, mac: true)     // page.width = 640
        check("narrow", 651, 500, mac: false)
    }

    /// MacBook 布局照 Duo：每行 15 单位、单一间距；F 行是普通键高的 0.55；方向键倒 T；触控板宽 = 两个 command 外沿
    func testMacBookGeometry() {
        for size in [Sizes.iv, Sizes.ih] {
            let (w, h) = (size.width, size.height)
            let layout = DeckLayout(size: CGSize(width: w, height: h))
            let b = KeyboardLayout(layout, symbols: false)
            XCTAssertTrue(b.mac)
            let fn = b.rows[0], num = b.rows[1], bottom = b.rows[5]
            XCTAssertEqual(fn.first!.frame.height, (num.first!.frame.height * 0.55).rounded(), accuracy: 0.01)
            // 每行左右对齐：最左键 x 相同，最右键右沿相同（误差 0.5pt）
            let lefts = b.rows.map { $0.first!.frame.minX }, rights = b.rows.map { $0.map(\.frame.maxX).max()! }
            for x in lefts { XCTAssertEqual(x, lefts[0], accuracy: 0.5) }
            for x in rights { XCTAssertEqual(x, rights[0], accuracy: 0.5) }
            // 倒 T：↑ 在 ↓ 正上方，← → 和 ↓ 底对齐
            let arrows = Dictionary(uniqueKeysWithValues: bottom.filter { ["left","up","down","right"].contains($0.name) }.map { ($0.name, $0.frame) })
            XCTAssertEqual(arrows["up"]!.minX, arrows["down"]!.minX, accuracy: 0.01)
            XCTAssertLessThan(arrows["up"]!.maxY, arrows["down"]!.minY)
            for k in ["left", "right"] { XCTAssertEqual(arrows[k]!.maxY, arrows["down"]!.maxY, accuracy: 0.01) }
            // 触控板：在托盘里、不压任何键；不是竖长条时宽 = 两个 command 外沿
            let pad = try! XCTUnwrap(b.pad, "\(w)x\(h) 应有触控板")
            XCTAssertTrue(CGRect(origin: .zero, size: b.tray).contains(pad))
            for cap in b.rows.flatMap({ $0 }) { XCTAssertFalse(cap.frame.intersects(pad), "\(cap.name) 压到触控板") }
            if pad.minY > bottom[0].frame.maxY {
                let cmds = bottom.filter { $0.name == "cmd" }.map(\.frame)
                XCTAssertEqual(pad.width, cmds[1].maxX - cmds[0].minX, accuracy: 0.5)
                // Duo：高度不超过宽 / 1.6（KeyboardDeck.swift:50）
                XCTAssertGreaterThanOrEqual(pad.width / pad.height, 1.6 - 0.01)
            }
            // Touch Bar 条与 F 行同一位置
            let bar = try! XCTUnwrap(b.touchBar)
            XCTAssertEqual(bar.minY, fn[0].frame.minY, accuracy: 0.01)
            XCTAssertEqual(bar.height, fn[0].frame.height, accuracy: 0.01)
        }
    }

    private func check(_ pose: String, _ w: CGFloat, _ h: CGFloat, mac: Bool, input: Bool = true) {
        let layout = DeckLayout(size: CGSize(width: w, height: h))
        XCTAssertEqual(layout.fullKeys, mac, pose)
        // 页面 + 四周边距正好等于系统给的尺寸
        XCTAssertEqual(layout.page.width + 2 * layout.margin, w, accuracy: 0.001, pose)
        XCTAssertEqual(layout.page.height + 2 * layout.margin, h, accuracy: 0.001, pose)
        for (symbols, globe) in mac ? [(false, false), (false, true)] : [(false, false), (true, false), (false, true), (true, true)] {
            let board = KeyboardLayout(layout, symbols: symbols, input: input, globe: globe)
            XCTAssertEqual(board.rows.flatMap { $0 }.filter { $0.name == "globe" }.count, globe ? 1 : 0, pose)
            let caps = board.rows.flatMap { $0 }
            XCTAssertEqual(board.rows.count, 6)
            XCTAssertEqual(board.rows.first?.count, mac ? 13 : 6)
            XCTAssertEqual(caps.filter { ["left", "up", "down", "right"].contains($0.name) }.count, 4)
            XCTAssertLessThanOrEqual(board.tray.height + board.inputHeight + board.inputGap, layout.page.height + 0.001, pose)
            // 触控板不压键、在托盘里
            if let pad = board.pad {
                XCTAssertTrue(CGRect(origin: .zero, size: board.tray).contains(pad), pose)
                XCTAssertFalse(caps.contains { $0.frame.intersects(pad) }, pose)
            }
            let bounds = CGRect(origin: .zero, size: board.tray)
            for (index, cap) in caps.enumerated() {
                let tag = "\(pose) \(cap.name) \(cap.frame)"
                let isFn = mac && board.rows[0].contains { $0.name == cap.name && $0.frame == cap.frame }
                let isArrow = ["left", "up", "down", "right"].contains(cap.name)
                // 最小可点：普通键 28…46 高（不拉成竖条）；F 行、MacBook 方向键（半高，同真机）≥ 15
                XCTAssertGreaterThanOrEqual(cap.frame.height, isFn || (mac && isArrow) ? 15 : (layout.short ? 34 : 28), tag)
                XCTAssertGreaterThanOrEqual(cap.frame.width, 26, tag)
                // 字母区不拉成竖条；手机式底行和方向键两行同高（≥ 73），不算
                let phoneBottom = !mac && board.rows[5].contains { $0.frame == cap.frame }
                if !isArrow && !phoneBottom { XCTAssertLessThanOrEqual(cap.frame.height, 46, tag) }
                XCTAssertTrue(bounds.contains(cap.frame), tag)
                XCTAssertFalse(caps.prefix(index).contains { $0.frame.intersects(cap.frame) }, tag)
            }
            if !symbols {
                let minima = board.rows.map { row -> String in
                    String(format: "%.1fx%.1f", row.map(\.frame.width).min() ?? 0, row.map(\.frame.height).min() ?? 0)
                }
                print("\(pose) page \(Int(layout.page.width))x\(Int(layout.page.height)) row min pt: \(minima.joined(separator: ", "))\(board.pad.map { String(format: " pad %.0fx%.0f", $0.width, $0.height) } ?? "")")
            }
        }
    }
}

/// 四种拿法下系统给每页的尺寸（pt）。截图时从 layout.log 读回来更新
enum Sizes {
    static let ov = CGSize(width: 382, height: 632)   // 外竖：竖条在右，状态+页签
    static let oh = CGSize(width: 594, height: 420)   // 外横：竖条在左
    static let iv = CGSize(width: 669, height: 734)   // 内竖：系统底部页签条 + 顶部导航栏
    static let ih = CGSize(width: 867, height: 623)   // 内横：竖条在右，状态+前台应用+页签
}
