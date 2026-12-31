#if os(macOS)
import AppKit
import SwiftUI
import XCTest
@testable import DeckCore
@testable import DeckUI

/// 假手指。位置记在窗口坐标里，`location(in:)` 按视图换算（跟系统对直接触摸的定义一致）；
/// `normalizedPosition` 是相对整块触摸屏（= 整个窗口）的，左下原点。
private final class FakeTouch: NSTouch {
    let key: NSString
    let win: CGPoint
    let screen: CGSize
    init(_ key: String, _ win: CGPoint, screen: CGSize) { self.key = key as NSString; self.win = win; self.screen = screen; super.init() }
    /// 每次给一个新对象，只保证相等
    override var identity: any NSCopying & NSObjectProtocol { NSMutableString(string: key) }
    override func location(in view: NSView?) -> NSPoint { view?.convert(win, from: nil) ?? win }
    override var normalizedPosition: NSPoint { NSPoint(x: win.x / screen.width, y: win.y / screen.height) }
}

@MainActor
final class TouchViewTests: XCTestCase {
    enum Ev: Equatable { case down(Int, CGPoint), up(Int) }
    private let screen = CGSize(width: 1240, height: 1080)
    private var log: [Ev] = []

    /// 井 200×150，左上角在内容坐标 (90, 60)，整体放大 2 倍，跟壳里一样用 scaleEffect
    private struct Host: View {
        let store: DeckStore
        var body: some View {
            TrackpadWell(store: store).frame(width: 200, height: 150).offset(x: 90, y: 60)
                .frame(width: 620, height: 540, alignment: .topLeading)
                .scaleEffect(2, anchor: .topLeading)
                .frame(width: 1240, height: 1080, alignment: .topLeading).ignoresSafeArea()
        }
    }

    private func rig() throws -> (DeckStore, NSWindow, TouchView) {
        let store = DeckStore.demo()
        let w = NSWindow(contentRect: CGRect(origin: .zero, size: screen), styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        let h = NSHostingView(rootView: Host(store: store)); h.sizingOptions = []
        w.contentView = h
        h.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date() + 0.1)
        func find(_ v: NSView) -> TouchView? { (v as? TouchView) ?? v.subviews.lazy.compactMap(find).first }
        let tv = try XCTUnwrap(find(h))
        log = []
        store.onTrackpad = { [weak self] f in
            switch f {
            case .touchDown(let id, let x, let y): self?.log.append(.down(id, CGPoint(x: x, y: y)))
            case .touchUp(let id): self?.log.append(.up(id))
            default: break
            }
        }
        return (store, w, tv)
    }
    /// 内容坐标（左上原点）→ 窗口坐标（左下原点）
    private func win(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * 2, y: screen.height - y * 2) }
    private func touch(_ k: String, _ p: CGPoint) -> FakeTouch { FakeTouch(k, p, screen: screen) }
    private func mouse(_ t: NSEvent.EventType, _ p: CGPoint, _ w: NSWindow, at: Double) -> NSEvent {
        NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: at, windowNumber: w.windowNumber, context: nil,
                           eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    func testCornersAndCenter() throws {
        let (_, w, tv) = try rig()
        XCTAssertEqual(tv.bounds.size, CGSize(width: 200, height: 150))
        for (i, p) in [(0.0, 0.0), (200, 0), (0, 150), (200, 150), (100, 75)].enumerated() {
            log = []
            tv.handle([touch("f\(i)", win(90 + p.0, 60 + p.1))], .began, t: Double(i))
            guard case .down(_, let got)? = log.first else { return XCTFail("没收到按下") }
            XCTAssertEqual(got.x, p.0, accuracy: 0.5); XCTAssertEqual(got.y, p.1, accuracy: 0.5)
            tv.handle([touch("f\(i)", win(90 + p.0, 60 + p.1))], .ended, t: Double(i) + 0.1)
        }
        // 鼠标顶替时同一套坐标
        log = []
        tv.mouseDown(with: mouse(.leftMouseDown, win(90 + 30, 60 + 20), w, at: 100))
        guard case .down(_, let m)? = log.first else { return XCTFail("鼠标没当成手指") }
        XCTAssertEqual(m.x, 30, accuracy: 0.5); XCTAssertEqual(m.y, 20, accuracy: 0.5)
    }

    func testStableIDsPerFinger() throws {
        let (_, _, tv) = try rig()
        tv.handle([touch("a", win(100, 100))], .began, t: 1)
        tv.handle([touch("b", win(150, 100))], .began, t: 1.01)
        tv.handle([touch("a", win(110, 100))], .moved, t: 1.02)
        tv.handle([touch("a", win(110, 100))], .ended, t: 1.03)
        tv.handle([touch("a", win(100, 100))], .began, t: 1.04)     // 同一 identity 再按下是新的一根
        tv.handle([touch("b", win(150, 100))], .cancelled, t: 1.05)
        let seq = log.map { e -> String in switch e { case .down(let i, _): "d\(i)"; case .up(let i): "u\(i)" } }
        XCTAssertEqual(seq, ["d1", "d2", "u1", "d3", "u2"])
    }

    func testLeavingWindowCancelsAll() throws {
        let (_, w, tv) = try rig()
        tv.handle([touch("a", win(100, 100)), touch("b", win(150, 100))], .began, t: 1)
        log = []
        w.contentView = NSView()
        XCTAssertEqual(log, [.up(1), .up(2)])
        log = []
        tv.handle([touch("a", win(100, 100))], .ended, t: 2)
        XCTAssertEqual(log, [], "取消过的手指不再抬起第二次")
    }

    func testOneTouchNeverGoesBothWays() throws {
        let (_, w, tv) = try rig()
        let p = win(100, 100)
        // 触摸先到，合成的鼠标后到：按着时、刚抬起时都不算
        tv.handle([touch("a", p)], .began, t: 10)
        tv.mouseDown(with: mouse(.leftMouseDown, p, w, at: 10.01))
        tv.handle([touch("a", p)], .ended, t: 10.1)
        tv.mouseUp(with: mouse(.leftMouseUp, p, w, at: 10.1))
        tv.mouseDown(with: mouse(.leftMouseDown, p, w, at: 10.2))
        tv.mouseUp(with: mouse(.leftMouseUp, p, w, at: 10.21))
        XCTAssertEqual(log.count, 2, "\(log)")
        // 鼠标先到：触摸一来就撤掉鼠标那根
        log = []
        tv.mouseDown(with: mouse(.leftMouseDown, p, w, at: 20))
        tv.handle([touch("b", p)], .began, t: 20.01)
        tv.mouseDragged(with: mouse(.leftMouseDragged, p, w, at: 20.02))
        tv.mouseUp(with: mouse(.leftMouseUp, p, w, at: 20.03))
        tv.handle([touch("b", p)], .ended, t: 20.04)
        let ids = log.map { e -> Int in switch e { case .down(let i, _), .up(let i): i } }
        XCTAssertEqual(ids, [2, 2, 3, 3], "\(log)")
    }
}
#endif
