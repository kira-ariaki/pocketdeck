import AppKit
import SwiftUI
import XCTest
@testable import DeckCore
@testable import DeckUI
@testable import ThorShell

/// 系统页和完整监视在下屏三种显示模式下的真实排版：把页面放进面板大小的窗口，读各块的实际位置。
@MainActor
class SystemPageTests: XCTestCase {
    class var language: String { "en" }
    private var before = "en"
    override func setUp() async throws { before = L10n.shared.language; L10n.shared.set(Self.language) }
    override func tearDown() async throws { L10n.shared.set(before) }

    private static let modes = [CGSize(width: 620, height: 540), CGSize(width: 1240, height: 1080), CGSize(width: 1024, height: 892), CGSize(width: 800, height: 697)]
    @MainActor private final class Box { var v: [String: CGRect] = [:] }

    /// 换算回 620×540 的点
    private func layout(_ store: DeckStore, _ mode: CGSize) -> [String: CGRect] {
        _ = NSApplication.shared
        let z = DeckPanel.zoom(for: mode), box = Box()
        store.page = .system
        let h = NSHostingView(rootView: Scaled(store: store, nav: ThorRoot.Nav(), zoom: z)
            .onPreferenceChange(LayoutProbe.self) { v in MainActor.assumeIsolated { box.v = v } })
        h.sizingOptions = []
        let w = NSWindow(contentRect: CGRect(x: -9000, y: -9000, width: mode.width, height: mode.height), styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = h
        w.orderFrontRegardless()
        RunLoop.main.run(until: Date() + 0.4)
        w.close()
        return box.v.mapValues { CGRect(x: $0.minX / z, y: $0.minY / z, width: $0.width / z, height: $0.height / z) }
    }
    /// 侧栏右边、四周留 6 点
    private let page = CGRect(x: 68, y: 6, width: 546, height: 528).insetBy(dx: -0.6, dy: -0.6)

    private func check(_ p: [String: CGRect], _ blocks: [String], _ tag: String) {
        for b in blocks { XCTAssertNotNil(p[b], "\(tag) 少了 \(b)") }
        for (k, r) in p where k != "content" { XCTAssertTrue(page.contains(r), "\(tag) \(k) 出界 \(r)") }
        let l = blocks.compactMap { b in p[b].map { (b, $0.insetBy(dx: 0.5, dy: 0.5)) } }
        for i in l.indices { for j in l.indices where j > i { XCTAssertFalse(l[i].1.intersects(l[j].1), "\(tag) \(l[i].0) 压着 \(l[j].0)") } }
    }
    private func rows(_ p: [String: CGRect], _ tag: String) {
        let cards = p.filter { $0.key.hasPrefix("card-") }.map { $0.value.insetBy(dx: 11, dy: 0) }
        let rs = p.filter { $0.key.hasPrefix("row-") }
        XCTAssertGreaterThan(rs.count, 0, tag)
        for (k, r) in rs { XCTAssertTrue(cards.contains { $0.insetBy(dx: -0.6, dy: 0).contains(r) }, "\(tag) \(k) 比卡片宽 \(r)") }
    }

    func testOverview() {
        for mode in Self.modes { for telemetry in [true, false] {
            let s = DeckStore.demo(); s.demoTelemetry(telemetry)
            let p = layout(s, mode), tag = "总览 \(mode) 遥测=\(telemetry)"
            check(p, ["summary", "perf", "media", "volume", "brightness", "shortcuts"], tag)
            for b in ["perf", "media", "volume", "brightness", "shortcuts"] { XCTAssertGreaterThanOrEqual(p[b]?.height ?? 0, 60, "\(tag) \(b)") }
            if let f = p["facts"], let c = p["summary"] { XCTAssertTrue(c.insetBy(dx: 14, dy: 0).contains(f), "\(tag) 圆环下一行放不下 \(f)") }
            XCTAssertEqual(p.keys.filter { $0.hasPrefix("ring-") }.count, telemetry ? 4 : 2, "没有来源的圆环不画")
        } }
    }

    func testMonitorFitsWithoutScrolling() throws {
        for mode in Self.modes {
            let s = DeckStore.demo(); s.monitorOpen = true
            let p = layout(s, mode), tag = "监视 \(mode)"
            check(p, ["back", "card-cpu", "card-memory", "card-net", "card-thermal", "card-pace", "card-battery"], tag)
            rows(p, tag)
            XCTAssertGreaterThanOrEqual(p["back"]?.height ?? 0, 44)
            let c = try XCTUnwrap(p["content"]), v = try XCTUnwrap(p["viewport"])
            XCTAssertLessThanOrEqual(c.height, v.height + 0.5, "\(tag) 要滚动才看得全")
            XCTAssertEqual(p.keys.filter { $0.hasPrefix("core-") }.count, 8)
        }
    }

    func testMonitorWithoutTelemetryHidesCards() {
        for mode in Self.modes {
            let s = DeckStore.demo(); s.demoTelemetry(false); s.monitorOpen = true
            let p = layout(s, mode)
            check(p, ["card-cpu", "card-memory", "card-net", "card-thermal", "card-missing"], "无遥测 \(mode)")
            XCTAssertNil(p["card-pace"]); XCTAssertNil(p["card-battery"])
        }
    }

    /// 最长的数字也不撑出卡片
    func testLongestValues() {
        let s = DeckStore.demo(); s.monitorOpen = true
        var m = s.mon!
        m.clocks = [.init(mhz: 2016, voteMHz: 2016), .init(mhz: 2803, voteMHz: 2803), .init(mhz: 3187, voteMHz: 3187)]
        for i in m.cores.indices where !m.cores[i].reserved { m.cores[i].load = 1 }
        m.cpu = 1; m.gpuBusy = 1; m.gpuMHz = 1000; m.temps = m.temps.map { .init(id: $0.id, celsius: 105) }
        m.fan = .init(rpm: 25500, duty: 100, neverStarted: true); m.throttle = 4; m.thermal = 3
        m.battery = .init(pct: 100, charging: false, external: false, mV: 4450, mA: -10240, temp: 100); m.power = .init(watts: 45.6, basis: "usb")
        s.mon = m
        rows(layout(s, Self.modes[1]), "最长")
        s.monitorOpen = false
        let p = layout(s, Self.modes[1])
        XCTAssertTrue(p["summary"]!.insetBy(dx: 14, dy: 0).contains(p["facts"]!), "\(p["facts"]!)")
    }

    func testLevels() {
        XCTAssertEqual(MonLevel.heat(69), .normal); XCTAssertEqual(MonLevel.heat(70), .warn); XCTAssertEqual(MonLevel.heat(85), .critical); XCTAssertEqual(MonLevel.heat(nil), .normal)
        let b = { (p: Double, c: Bool?) in MonReading.Battery(pct: p, charging: c, external: nil, mV: nil, mA: nil, temp: nil) }
        XCTAssertEqual(MonLevel.battery(b(15, false)), .warn); XCTAssertEqual(MonLevel.battery(b(15, true)), .normal); XCTAssertEqual(MonLevel.battery(b(5, nil)), .critical)
        XCTAssertGreaterThanOrEqual(MonFont.small, 12)
    }

    /// 面板收到按下就算有手指，抬起才算没有
    func testPanelTracksFinger() {
        let store = DeckStore.demo(), p = Shots.panel(zoom: 1, screenScale: 1, store: store, nav: ThorRoot.Nav())
        defer { p.close() }
        func ev(_ t: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: t, location: NSPoint(x: 300, y: 300), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: p.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        p.sendEvent(ev(.leftMouseDown)); XCTAssertTrue(store.fingers.contains("mouse"))
        p.sendEvent(ev(.leftMouseUp)); XCTAssertEqual(store.fingers, [])
    }
}

/// The same layout checks in Chinese
@MainActor
final class SystemPageChineseTests: SystemPageTests {
    override class var language: String { "zh-Hans" }
}
