import XCTest
@testable import PocketDeckCore

/// 手柄（§16）。PadMap 是纯逻辑；Host 部分用假的内核读写和 record 注入器。
final class PadMapTests: XCTestCase {
    private func s(_ b: UInt16 = 0, _ f: (inout PadState) -> Void = { _ in }) -> PadState { var p = PadState(); p.buttons = b; p.frames = 1; f(&p); return p }
    private func desk() -> PadMap { var m = PadMap(); _ = m.set(desktop: true); _ = m.step(s(), at: 0); return m }

    func testPrintedLabels() {
        // 位：4 上 X，5 左 Y，6 右 A，7 下 B
        for (bit, want) in [(6, PadOut.button("left", true)), (4, .button("right", true)), (7, .back), (5, .keyboard)] {
            var m = desk()
            XCTAssertEqual(m.step(s(1 << UInt16(bit)), at: 0.01), [want])
        }
        XCTAssertEqual(PadMap.backKey("com.apple.Safari").code, 33); XCTAssertEqual(PadMap.backKey("com.apple.Terminal").code, 53)
    }
    func testParse() {
        var b = [UInt8](repeating: 0, count: 32)
        b[0...3] = [0x54, 0x41, 0x50, 0x31]; b[4] = 7; b[12] = 2; b[16] = 0x40; b[17] = 0x80; b[22] = 0x80; b[23] = 0xfa
        let p = PadState(bytes: b)
        XCTAssertEqual(p?.buttons, 0x8040); XCTAssertEqual(p?.lx, -1408); XCTAssertEqual(p?.ctl, 2); XCTAssertEqual(p?.frames, 7)
        b[0] = 0; XCTAssertNil(PadState(bytes: b)); XCTAssertNil(PadState(bytes: []))
    }
    func testPointerAndScrollDirections() {
        var m = desk(), x = 0.0, y = 0.0, up = 0.0
        for i in 1...125 { for o in m.step(s { $0.lx = 1408; $0.ry = -1408 }, at: Double(i) * 0.008) {
            if case .move(let a, let b) = o { x += a; y += b }
            if case .scroll(_, let d) = o { up += d }
        } }
        XCTAssertEqual(x, PadMap.pointerSpeed, accuracy: 2); XCTAssertEqual(y, 0); XCTAssertEqual(up, PadMap.scrollSpeed, accuracy: 2)
        // T32 实测的静止偏移不动指针
        for i in 126...250 { XCTAssertEqual(m.step(s { $0.lx = -88; $0.ly = 88; $0.rx = 34; $0.ry = 15 }, at: Double(i) * 0.008), []) }
        // 一次卡顿不甩出去
        var k = desk(); _ = k.step(s { $0.lx = 1408 }, at: 1)
        if case .move(let a, _)? = k.step(s { $0.lx = 1408 }, at: 9).first { XCTAssertLessThanOrEqual(a, PadMap.pointerSpeed * 0.05 + 80) } else { XCTFail() }
    }
    func testArrowRepeats() {
        var m = desk()
        XCTAssertEqual(m.step(s(1), at: 1), [.key(126, down: true, rep: false)])
        XCTAssertEqual(m.step(s(1), at: 1.3), [])
        XCTAssertEqual(m.step(s(1), at: 1.41), [.key(126, down: true, rep: true)])
        XCTAssertEqual(m.step(s(), at: 1.42), [.key(126, down: false, rep: false)])
    }
    func testModeSwitch() {
        for chord in [PadKey.back, PadKey.select | PadKey.start] {
            var m = PadMap()
            XCTAssertEqual(m.step(s(chord), at: 1), []); XCTAssertEqual(m.step(s(chord), at: 1.5), [])
            XCTAssertEqual(m.step(s(chord), at: 1.61), [.toggle]); _ = m.set(desktop: true)
            XCTAssertEqual(m.step(s(chord), at: 3), [], "一直按着只换一次")
            XCTAssertEqual(m.step(s(), at: 3.1), [], "松开不触发短按")
        }
        var g = PadMap()
        XCTAssertEqual(g.step(s(PadKey.a) , at: 1), [], "游戏模式不动指针")
    }
    func testShortPresses() {
        var m = desk()
        _ = m.step(s(PadKey.start), at: 1); XCTAssertEqual(m.step(s(), at: 1.1), [.missionControl])
        _ = m.step(s(PadKey.select), at: 2); XCTAssertEqual(m.step(s(), at: 2.1), [.launchpad])
        _ = m.step(s(PadKey.start | PadKey.select), at: 3); _ = m.step(s(PadKey.start), at: 3.1); XCTAssertEqual(m.step(s(), at: 3.2), [])
        _ = m.step(s(PadKey.start), at: 4); XCTAssertEqual(m.step(s(), at: 4.1), [.missionControl])
    }
    func testReleaseWhenLeaving() {
        var m = desk()
        _ = m.step(s(PadKey.a | PadKey.up), at: 1)
        XCTAssertEqual(m.set(desktop: false), [.button("left", false), .key(126, down: false, rep: false)])
        _ = m.set(desktop: true)
        XCTAssertEqual(m.step(s(PadKey.a), at: 2), [], "没松开的键不算新按下")
        _ = m.step(s(), at: 2.1); XCTAssertEqual(m.step(s(PadKey.a), at: 2.2), [.button("left", true)])
    }
}

final class PadHostTests: XCTestCase {
    func testLeaseReleaseAndLayout() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pd-pad-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let h = PDHost(config: .fromEnvironment(["PD_DATA_DIR": dir.path, "PD_INJECTOR": "record", "PD_PAD": "1"]))
        h.devices = DeviceStore(url: h.config.devicesFile); h.settings = SettingsStore(url: h.config.settingsFile)
        h.setInjector("record")
        var now = PadState(), written = [Int32]()
        now.frames = 1
        h.pad.read = { now }; h.pad.write = { written.append($0); return true }
        XCTAssertEqual(h.padControl(["desktop": true])["error"] as? String, "no_pad")
        h.padLook(); h.pad.timer?.cancel()
        XCTAssertEqual(written, [0], "默认按印的字、游戏模式")
        XCTAssertEqual(h.padControl(["desktop": true, "layout": "position"])["ok"] as? Bool, true); h.pad.timer?.cancel()
        XCTAssertEqual(written.last, 3)
        XCTAssertEqual(jsonBool(SettingsStore(url: h.config.settingsFile).extra["pad_position"]), true)
        written = []
        for i in 0..<125 { h.padPoll(at: 100 + Double(i) * 0.008) }
        XCTAssertEqual(written, [3, 3], "每 0.5 秒续一次")
        now.buttons = PadKey.a; h.padPoll(at: 102); XCTAssertEqual(h.states["pad"]?.buttons, ["left"])
        now.ageMs = 500; h.padPoll(at: 102.1); XCTAssertNil(h.states["pad"], "断流就松开")
        now.ageMs = 0; now.buttons = 0; h.padPoll(at: 102.2)
        h.prepareShutdown(); h.pad.timer?.cancel()
        XCTAssertEqual(written.last, 1, "退出时还给游戏，键位留着")
        h.settings = SettingsStore(url: h.config.settingsFile); h.pad.present = false; written = []
        h.padLook(); h.pad.timer?.cancel()
        XCTAssertEqual(written, [1], "存过按位置的，重启后不被默认值盖掉")
        XCTAssertEqual(h.padControl(["layout": "nintendo"])["error"] as? String, "bad_args")
    }
}
