// 早先网页版的 20-pad.spec.mjs 逐条翻译。手指轨迹、时间间隔与期望消息序列照原文；
// 网页版用真实时间 + CDP 触摸，这里用虚拟时钟：每次等待按 60Hz 调 tick（相当于 requestAnimationFrame）。
import XCTest
@testable import DeckCore

/// 虚拟时间的触摸驱动，对应 lib.mjs 的 touchDriver
@MainActor
final class PadRig {
    let tp = TrackpadDriver()
    var msgs: [PointerMsg] = []
    var fb: [TrackpadFeedback] = []
    var t = 1000.0                 // ms
    var ids: [Int] = []
    var nextId = 0
    var sens = 1.0

    init() {
        tp.send = { [unowned self] in self.msgs.append($0) }
        tp.sens = { [unowned self] in self.sens }
        tp.feedback = { [unowned self] in self.fb.append($0) }
    }

    /// 等 ms 毫秒，期间每 16.67ms 一帧 tick
    func sleep(_ ms: Double) {
        let end = t + ms
        var next = (t / (1000.0 / 60)).rounded(.down) * (1000.0 / 60) + 1000.0 / 60
        while next <= end { t = next; tp.tick(t: t / 1000); next += 1000.0 / 60 }
        t = end
    }
    func down(_ pts: [(Double, Double)]) {
        ids = pts.indices.map { _ in nextId += 1; return nextId }
        for (i, p) in pts.enumerated() { tp.down(id: ids[i], x: p.0, y: p.1, t: t / 1000) }
    }
    func move(_ pts: [(Double, Double)]) {
        for (i, p) in pts.enumerated() { tp.move(id: ids[i], x: p.0, y: p.1, t: t / 1000) }
    }
    func up() { for id in ids { tp.up(id: id, t: t / 1000, cancelled: false) }; ids = [] }
    func drag(_ from: [(Double, Double)], _ to: [(Double, Double)], _ steps: Int = 10, _ dt: Double = 16) {
        down(from)
        for i in 1...steps {
            let k = Double(i) / Double(steps)
            sleep(dt)
            move(from.indices.map { j in (from[j].0 + (to[j].0 - from[j].0) * k, from[j].1 + (to[j].1 - from[j].1) * k) })
        }
    }
    func tap(_ pts: [(Double, Double)], _ hold: Double = 40) { down(pts); sleep(hold); up() }
    func clear() { msgs = []; fb = [] }

    var btn: [String] {
        msgs.compactMap {
            if case let .button(r, d, f) = $0 { return "\(r ? "right" : "left"):\(d ? "down" : "up")\(f ? ":fresh" : "")" }
            return nil
        }
    }
    var moves: [(Double, Double)] { msgs.compactMap { if case let .move(x, y) = $0 { return (x, y) }; return nil } }
    var scrolls: [(dx: Double, dy: Double, ph: ScrollPhase?)] {
        msgs.compactMap { if case let .scroll(x, y, p) = $0 { return (x, y, p) }; return nil }
    }
    /// (g, phase, v)
    var gestures: [(String, String, Double)] {
        msgs.compactMap {
            switch $0 {
            case let .magnify(p, v): return ("mag", p.rawValue, v)
            case let .rotate(p, v): return ("rot", p.rawValue, v)
            case .smartZoom: return ("smart", "e", 0)
            default: return nil
            }
        }
    }
}

private func k(_ v: Double) -> Double { min(4, 1.4 + v * 0.12) }
private let cx = 200.0, cy = 300.0

@MainActor
final class PadSpecTests: XCTestCase {
    func test01_单指拖_move序列_总位移符合加速曲线() {
        let s = PadRig()
        let step = 10.0, n = 12
        s.drag([(cx - 60, cy)], [(cx - 60 + step * Double(n), cy + step * Double(n) / 2)], n, 20)
        s.up(); s.sleep(100)
        let mv = s.moves
        XCTAssertGreaterThanOrEqual(mv.count, n - 2)
        let sx = mv.reduce(0) { $0 + $1.0 }, sy = mv.reduce(0) { $0 + $1.1 }
        let rx = step * Double(n), ry = step * Double(n) / 2
        let want = k(hypot(step, step / 2))
        XCTAssertLessThan(abs(sx / rx - want) / want, 0.15)
        XCTAssertLessThan(abs(sy / ry - want) / want, 0.15)
        XCTAssert(sx > rx * 1.4 && sx < rx * 4)
        XCTAssertEqual(s.btn, [])
    }

    func test02_灵敏度乘到move上() {
        let s = PadRig()
        s.sens = 2
        s.drag([(cx, cy)], [(cx + 100, cy)], 10, 20)
        s.up()
        let sx = s.moves.reduce(0) { $0 + $1.0 }
        let want = 100 * k(10) * 2
        XCTAssertLessThan(abs(sx - want) / want, 0.15, "灵敏度 2 总位移 \(sx) 应约 \(want)")
    }

    func test03_单指轻点_左键下上() {
        let s = PadRig()
        s.tap([(cx, cy)], 60); s.sleep(400)
        XCTAssertEqual(s.btn, ["left:down", "left:up"])
        XCTAssertEqual(s.moves.count, 0)
        XCTAssert(s.fb.contains(.tap(x: cx, y: cy)))
    }

    func test04_按住超过250ms再抬起不算轻点() {
        let s = PadRig()
        s.tap([(cx, cy)], 320); s.sleep(100)
        XCTAssertEqual(s.btn, [])
    }

    func test05_两指轻点_右键() {
        let s = PadRig()
        s.tap([(cx - 30, cy), (cx + 30, cy)], 60)
        XCTAssertEqual(s.btn, [], "右键要等 smartGap 之后才发")
        s.sleep(450)
        XCTAssertEqual(s.btn, ["right:down", "right:up"])
        XCTAssert(s.fb.contains(.rightTap(x: cx, y: cy)))
    }

    func test06_两指快速轻点两下_smart_不发右键() {
        let s = PadRig()
        s.tap([(cx - 30, cy), (cx + 30, cy)], 50); s.sleep(90)
        s.tap([(cx - 30, cy), (cx + 30, cy)], 50); s.sleep(450)
        XCTAssertEqual(s.gestures.map(\.0), ["smart"])
        XCTAssertEqual(s.btn, [])
    }

    func test07_两指上下拖_scroll_bce_dy符号随手指() {
        let s = PadRig()
        s.drag([(cx - 30, cy - 80), (cx + 30, cy - 80)], [(cx - 30, cy + 80), (cx + 30, cy + 80)], 16, 20)
        s.sleep(150); s.up(); s.sleep(100)
        var sc = s.scrolls
        XCTAssertEqual(sc.first?.ph, .b)
        XCTAssertEqual(sc.last?.ph, .e)
        let mid = sc.dropFirst().dropLast()
        XCTAssert(mid.count >= 3 && mid.allSatisfy { $0.ph == .c })
        XCTAssert(sc.filter { $0.ph != .e }.allSatisfy { $0.dy > 0 && $0.dy == $0.dy.rounded() && $0.dx == $0.dx.rounded() })
        let total = sc.reduce(0) { $0 + $1.dy }
        XCTAssert(total >= (160 - 14) * 2 - 2 && total <= 160 * 2 + 1, "滚动总量 \(total)")
        XCTAssertFalse(sc.contains { $0.ph == .mb || $0.ph == .mc || $0.ph == .me }, "慢松手没有惯性")
        s.clear()
        s.drag([(cx - 30, cy + 80), (cx + 30, cy + 80)], [(cx - 30, cy - 40), (cx + 30, cy - 40)], 10, 20)
        s.sleep(150); s.up()
        sc = s.scrolls.filter { $0.ph != .e }
        XCTAssert(!sc.isEmpty && sc.allSatisfy { $0.dy < 0 })
        XCTAssertEqual(s.btn, [])
    }

    func test08_两指快速松手_惯性_衰减且收尾() {
        let s = PadRig()
        s.drag([(cx - 30, cy - 100), (cx + 30, cy - 100)], [(cx - 30, cy + 100), (cx + 30, cy + 100)], 8, 12)
        s.up(); s.sleep(2500)
        let sc = s.scrolls
        let ph = sc.map { $0.ph }
        let ie = ph.firstIndex(of: .e), imb = ph.firstIndex(of: .mb), ime = ph.firstIndex(of: .me)
        XCTAssertNotNil(ie); XCTAssertNotNil(imb); XCTAssertNotNil(ime)
        guard let ie, let imb, let ime else { return }
        XCTAssert(ie > 0 && imb > ie && ime > imb, "顺序 e → mb → me")
        XCTAssertEqual(ime, ph.count - 1, "me 收尾")
        let mom = Array(sc[imb..<ime])
        XCTAssert(mom.dropFirst().allSatisfy { $0.ph == .mc })
        XCTAssert(mom.allSatisfy { $0.dy > 0 })
        XCTAssertGreaterThanOrEqual(mom.count, 10)
        let a = mom.prefix(5).reduce(0) { $0 + $1.dy } / 5, b = mom.suffix(5).reduce(0) { $0 + $1.dy } / 5
        XCTAssertGreaterThan(a, b * 2, "衰减 \(a) → \(b)")
        XCTAssert(s.fb.contains { if case .scroll(_, _, true) = $0 { return true }; return false })
    }

    func test09_惯性中手指再按下_立刻补me() {
        let s = PadRig()
        s.drag([(cx - 30, cy - 100), (cx + 30, cy - 100)], [(cx - 30, cy + 100), (cx + 30, cy + 100)], 8, 12)
        s.up(); s.sleep(150)
        s.down([(cx, cy)]); s.sleep(30)
        let n = s.scrolls.count
        XCTAssertEqual(s.scrolls.last?.ph, .me)
        s.sleep(200)
        XCTAssertEqual(s.scrolls.count, n)
        s.up()
    }

    func test10_点一下再按住拖_fresh() {
        let s = PadRig()
        s.tap([(cx, cy)], 50); s.sleep(120)
        s.down([(cx, cy)]); s.sleep(200)
        for i in 1...8 { s.move([(cx + Double(i) * 6, cy + Double(i) * 3)]); s.sleep(16) }
        s.up(); s.sleep(400)
        XCTAssertEqual(s.btn, ["left:down", "left:up", "left:down:fresh", "left:up"])
        let iDown = s.msgs.firstIndex { if case .button(_, _, true) = $0 { return true }; return false }!
        let iUp = s.msgs.lastIndex { if case .button = $0 { return true }; return false }!
        XCTAssertGreaterThanOrEqual(s.msgs[(iDown + 1)..<iUp].filter { if case .move = $0 { return true }; return false }.count, 5)
        XCTAssert(s.fb.contains(.dragBegan) && s.fb.contains(.dragEnded))
    }

    func test11_点一下再快速拖_不等150ms也算拖() {
        let s = PadRig()
        s.tap([(cx, cy)], 50); s.sleep(100)
        s.drag([(cx, cy)], [(cx + 60, cy)], 6, 12)
        s.up(); s.sleep(350)
        XCTAssertEqual(s.btn, ["left:down", "left:up", "left:down:fresh", "left:up"])
    }

    func test12_双击_两组左键_没有fresh() {
        let s = PadRig()
        s.tap([(cx, cy)], 50); s.sleep(100)
        s.tap([(cx, cy)], 60); s.sleep(350)
        XCTAssertEqual(s.btn, ["left:down", "left:up", "left:down", "left:up"])
    }

    func test13_长按400ms_左键下_拖动_抬起松开() {
        let s = PadRig()
        s.down([(cx, cy)]); s.sleep(520)
        XCTAssertEqual(s.btn, ["left:down"])
        for i in 1...6 { s.move([(cx + Double(i) * 8, cy)]); s.sleep(16) }
        s.up(); s.sleep(50)
        XCTAssertEqual(s.btn, ["left:down", "left:up"])
        XCTAssertGreaterThanOrEqual(s.moves.count, 4)
    }

    func test14_捏合_mag_bce_张开v为正() {
        let s = PadRig()
        s.drag([(cx - 40, cy), (cx + 40, cy)], [(cx - 90, cy), (cx + 90, cy)], 12, 16)
        s.up(); s.sleep(100)
        let g = s.gestures
        XCTAssert(g.allSatisfy { $0.0 == "mag" })
        XCTAssertEqual(g.first?.1, "b"); XCTAssertEqual(g.last?.1, "e")
        let mid = g.dropFirst().dropLast()
        XCTAssert(mid.count >= 3 && mid.allSatisfy { $0.1 == "c" && $0.2 > 0 })
        let sum = mid.reduce(0) { $0 + $1.2 }
        XCTAssert(sum > 1.25 - 0.14 && sum < 1.26, "缩放增量之和 \(sum)")
        XCTAssertEqual(s.scrolls.count, 0)
        XCTAssert(s.fb.contains(.gestureEnded))
    }

    func test15_旋转_rot_bce_逆时针为正() {
        let s = PadRig()
        let r = 60.0, n = 12
        var steps: [[(Double, Double)]] = []
        for i in 0...n {
            let a = -(Double.pi / 3) * (Double(i) / Double(n))
            steps.append([(cx - r * cos(a), cy - r * sin(a)), (cx + r * cos(a), cy + r * sin(a))])
        }
        s.down(steps[0])
        for p in steps.dropFirst() { s.sleep(16); s.move(p) }
        s.up(); s.sleep(100)
        let g = s.gestures
        XCTAssert(!g.isEmpty && g.allSatisfy { $0.0 == "rot" })
        XCTAssertEqual([g.first!.1, g.last!.1], ["b", "e"])
        let sum = g.dropFirst().dropLast().reduce(0) { $0 + $1.2 }
        XCTAssert(sum > 50 && sum < 65, "总角度 \(sum)")
    }

    // 16「下方左键 / 右键」：DeckStore 没有下方按键的接口（见回报），这里没法翻。

    func test17_拖动锁定_按住左键_再点松开() {
        let s = PadRig()
        var lockState: [Bool] = []
        s.tp.onDragLockChange = { lockState.append($0) }
        s.tp.setDragLock(true); s.sleep(50)
        XCTAssertEqual(s.btn, ["left:down"])
        XCTAssertEqual(lockState, [true])
        s.drag([(cx, cy)], [(cx + 50, cy)], 5, 16)
        s.up()
        XCTAssertEqual(s.btn, ["left:down"], "锁定中拖动不松开")
        XCTAssertGreaterThan(s.moves.count, 0)
        s.tp.setDragLock(false); s.sleep(50)
        XCTAssertEqual(s.btn, ["left:down", "left:up"])
        XCTAssertEqual(lockState, [true, false])
    }

    // 17b 网页版语义：锁定中在板上轻点一下也解锁
    func test17b_锁定中轻点解锁() {
        let s = PadRig()
        s.tp.setDragLock(true)
        s.tap([(cx, cy)], 50); s.sleep(50)
        XCTAssertEqual(s.btn, ["left:down", "left:up"])
        XCTAssertFalse(s.tp.dragLocked)
    }

    // 18 租约：见 SessionTests.testLeaseByOtherBlocksPointer（要走 DeckStore 才有租约状态）

    // —— dock 手势（Mirror.swift MultiSwipe，只做反馈）——
    func testDock三指横扫只反馈不发消息() {
        let s = PadRig()
        s.tp.box = (400, 600)
        s.drag([(100, 300), (150, 300), (200, 300)], [(20, 300), (70, 300), (120, 300)], 8, 16)
        s.up(); s.sleep(50)
        XCTAssertEqual(s.msgs, [], "协议 v1 没有 dock 消息")
        let docks = s.fb.compactMap { f -> (Int, Bool, Double, Bool)? in
            if case let .dock(n, h, p, e) = f { return (n, h, p, e) }; return nil
        }
        XCTAssertGreaterThanOrEqual(docks.count, 3)
        XCTAssert(docks.allSatisfy { $0.0 == 3 && $0.1 })
        XCTAssertEqual(docks.last?.3, true)
        XCTAssertEqual(docks.last!.2, 80.0 / 200, accuracy: 1e-9, "左扫 80pt / 半宽 200 → +0.4")
    }

    func testDock四指上扫() {
        let s = PadRig()
        s.tp.box = (400, 600)
        let from = [(100.0, 400.0), (150, 400), (200, 400), (250, 400)]
        s.drag(from, from.map { ($0.0, $0.1 - 120) }, 6, 16)
        s.up()
        guard case let .dock(n, h, p, e)? = s.fb.last(where: { if case .dock = $0 { return true }; return false }) else {
            return XCTFail("没有 dock")
        }
        XCTAssertEqual(n, 4); XCTAssertFalse(h); XCTAssertTrue(e)
        XCTAssertEqual(p, 0.4, accuracy: 1e-9)
        XCTAssertEqual(s.msgs, [])
    }

    func test两指滚动中落第三指_收尾滚动转dock() {
        let s = PadRig()
        s.drag([(170, 200), (230, 200)], [(170, 260), (230, 260)], 6, 16)
        XCTAssertEqual(s.scrolls.first?.ph, .b)
        s.tp.down(id: 99, x: 300, y: 260, t: s.t / 1000)
        XCTAssertEqual(s.scrolls.last?.ph, .e, "第三指落下时两指滚动收尾")
        let n = s.msgs.count
        s.sleep(16)
        s.tp.move(id: s.ids[0], x: 170, y: 330, t: s.t / 1000)
        s.sleep(16)
        s.up(); s.tp.up(id: 99, t: s.t / 1000, cancelled: false)
        XCTAssertEqual(s.msgs.count, n, "之后不再发协议消息")
    }

    func testScrollStream整数与零头() {
        var st = ScrollStream()
        XCTAssertNil(st.delta(1, 1))
        _ = st.begin()
        XCTAssertNil(st.delta(0.4, 0.4))
        XCTAssertEqual(st.delta(0.7, -1.5), .scroll(dx: 1, dy: -1, phase: .b))
        XCTAssertEqual(st.delta(0.95, 0), .scroll(dx: 1, dy: 0, phase: .c))
        XCTAssertEqual(st.coast(), [.scroll(dx: 0, dy: 0, phase: .e)])
        XCTAssertEqual(st.delta(3, 0), .scroll(dx: 3, dy: 0, phase: .mb))
        XCTAssertEqual(st.end(), [.scroll(dx: 0, dy: 0, phase: .me)])
        XCTAssertEqual(st.end(), [])
    }
}
