import XCTest
@testable import DeckCore

@MainActor
final class MonitorTests: XCTestCase {
    private let null = NSNull()
    private func full() -> [String: Any] {
        ["type": "mon", "platform": "thor", "telemetry": "ok", "ts": 1, "cpu": 0.28,
         "cores": [["id": 0, "cluster": 0, "load": 0.36, "reserved": false], ["id": 6, "cluster": 1, "load": null, "reserved": true]],
         "clocks": [["mhz": 1555, "vote_mhz": 2016], ["mhz": null, "vote_mhz": 2227]],
         "mem": ["total": 16e9, "used": 8e9, "compressed": 9e8, "swap": 0], "net": ["rx": 100, "tx": 0, "ifs": ["en0"]],
         "thermal": 1, "throttle": 0, "temps": [["id": "cpu7", "c": 79.3], ["id": "gpu", "c": 60]], "gpu": ["busy_est": 0.42, "vote_mhz": null],
         "fan": ["rpm": null, "duty": 58.8, "never_started": true],
         "pace": ["top": ["hz": 60, "still": true, "fps": null, "p50": null, "p90": null, "max": null, "window_s": null], "bottom": null],
         "battery": ["pct": 76, "charging": null, "external": false, "mv": 3912, "ma": -1610, "temp": null],
         "power": ["est_w": 6.3, "basis": "battery"], "volume": ["level": 0.5, "muted": null], "pending": ["gpu_busy"], "missing": ["fan_rpm"]]
    }

    func testDecodeKeepsNullApartFromZero() {
        let r = WireCodec.mon(full())
        XCTAssertTrue(r.thor); XCTAssertFalse(r.refused)
        XCTAssertNil(r.cores[1].load); XCTAssertTrue(r.cores[1].reserved)
        XCTAssertNil(r.clocks?[1].mhz); XCTAssertEqual(r.clocks?[1].voteMHz, 2227)
        XCTAssertEqual(r.memory?.swap, 0); XCTAssertEqual(r.net?.tx, 0); XCTAssertEqual(r.throttle, 0)
        XCTAssertNil(r.gpuMHz); XCTAssertEqual(r.gpuBusy, 0.42)
        XCTAssertNil(r.fan?.rpm); XCTAssertEqual(r.fan?.neverStarted, true)
        XCTAssertEqual(r.top?.still, true); XCTAssertNil(r.top?.fps); XCTAssertNil(r.bottom)
        XCTAssertNil(r.battery?.temp); XCTAssertNil(r.battery?.charging); XCTAssertEqual(r.battery?.external, false)
        XCTAssertEqual(r.hottest?.id, "cpu7"); XCTAssertEqual(r.missing, ["fan_rpm"]); XCTAssertEqual(r.pending, ["gpu_busy"])
    }

    func testAllNullIsAllNil() {
        var o = full()
        for k in o.keys where k != "type" { o[k] = null }
        XCTAssertEqual(WireCodec.mon(o), MonReading())
    }

    func testSubscribeHistoryAndDisconnect() {
        let r = Rig(); r.pairAndWelcome()
        r.ws.recv(full()); XCTAssertNil(r.store.mon, "没订阅不收")
        r.store.subscribeMon(true); r.store.subscribeMon(true)
        XCTAssertEqual(r.inputs("mon.subscribe").map { $0["on"] as? Bool }, [true])
        for _ in 0..<70 { r.ws.recv(full()) }
        XCTAssertEqual(r.store.monHistory.count, 60)
        r.ws.drop()
        XCTAssertNil(r.store.mon, "断线后不留旧读数"); XCTAssertEqual(r.store.monHistory, [])
        r.sched.advance(30); r.ws.open(); r.ws.recv(Rig.welcome)
        XCTAssertEqual(r.inputs("mon.subscribe").count, 1, "重连后自动重订")
        r.ws.recv(full()); XCTAssertNotNil(r.store.mon)
        r.store.subscribeMon(false); XCTAssertNil(r.store.mon)
    }

    func testDeckToggle() {
        let r = Rig(platform: "macos"); r.pairAndWelcome()
        r.ws.recv(["type": "deck.toggle"])      // 没有壳接：忽略
        var n = 0
        r.store.toggleDeck = { n += 1 }
        r.ws.recv(["type": "deck.toggle"])
        XCTAssertEqual(n, 1); XCTAssertEqual(r.store.conn, .connected)
    }

    func testOldHost() {
        let r = Rig(); r.pairAndWelcome()
        r.store.subscribeMon(true)
        r.ws.recv(["type": "error", "code": "unknown_type", "message": "未知消息类型"])
        XCTAssertNil(r.store.notice); XCTAssertNil(r.store.mon); XCTAssertNil(r.store.inputSource)
        XCTAssertEqual(r.store.conn, .connected)
    }

    func testVolumeIsThrottledAndLastValueSent() {
        let r = Rig(); r.pairAndWelcome()
        r.store.subscribeMon(true); r.ws.recv(full())
        for i in 0..<10 { r.store.setVolume(Double(i) / 10, final: false); r.sched.advance(0.01) }
        XCTAssertEqual(r.inputs("volume.set").count, 2)
        r.store.setVolume(1.7, final: true)
        XCTAssertEqual(r.inputs("volume.set").last?["level"] as? Double, 1)
        XCTAssertEqual(r.store.mon?.volume?.level, 1)
    }
}

@MainActor
final class KeyboardAssistTests: XCTestCase {
    private var saved: Any?
    override func setUp() async throws { saved = UserDefaults.standard.object(forKey: "pd.followFocus"); UserDefaults.standard.removeObject(forKey: "pd.followFocus") }
    override func tearDown() async throws { UserDefaults.standard.set(saved, forKey: "pd.followFocus") }

    private func rig(follow: Bool = true) -> Rig {
        let r = Rig()
        if follow { r.store.defaultFollowFocus(true) }
        r.pairAndWelcome()
        return r
    }
    private func editing(_ r: Rig, _ on: Bool?) {
        r.ws.recv(["type": "kbd", "ime": ["id": "a.ITABC", "name": "拼音 - 简体", "short": "拼音", "count": 2], "editing": on ?? NSNull()])
    }

    func testDefaultOffAndDefaultNotStored() {
        let r = rig(follow: false)
        XCTAssertFalse(r.store.followFocus)
        XCTAssertEqual(r.inputs("kbd.subscribe").last?["focus"] as? Bool, false)
        editing(r, true); XCTAssertEqual(r.store.page, .trackpad)
        r.store.defaultFollowFocus(true)
        XCTAssertNil(UserDefaults.standard.object(forKey: "pd.followFocus"))
        r.store.followFocus = false; r.store.defaultFollowFocus(true)
        XCTAssertFalse(r.store.followFocus, "用户关过就不再套默认值")
    }

    func testSwitchesAndReturns() {
        let r = rig()
        XCTAssertEqual(r.inputs("kbd.subscribe").last?["focus"] as? Bool, true)
        r.store.page = .system
        editing(r, nil); XCTAssertEqual(r.store.page, .system)
        editing(r, true); XCTAssertEqual(r.store.page, .keyboard)
        editing(r, false); XCTAssertEqual(r.store.page, .system)
        // 自己切过页就不再替他切回
        editing(r, true); r.store.page = .apps; r.store.page = .keyboard
        editing(r, false); XCTAssertEqual(r.store.page, .keyboard)
    }

    func testNeverWhileFingerDown() {
        let r = rig()
        r.store.fingerDown("touch"); r.store.fingerDown("mouse")
        editing(r, true); XCTAssertEqual(r.store.page, .trackpad)
        r.store.fingerUp("touch"); XCTAssertEqual(r.store.page, .trackpad)
        r.store.fingerUp("mouse"); XCTAssertEqual(r.store.page, .keyboard)
        r.store.fingerDown("touch"); editing(r, false); editing(r, true); r.store.fingerUp("touch")
        XCTAssertEqual(r.store.page, .keyboard, "只认最后一次")
    }

    func testGlobe() {
        let r = rig(follow: false)
        editing(r, nil); XCTAssertEqual(r.store.inputSource?.short, "拼音")
        r.store.nextInputSource(); XCTAssertEqual(r.inputs("ime.next").count, 1); XCTAssertNotNil(r.inputs("ime.next")[0]["seq"])
        r.ws.recv(["type": "kbd", "ime": ["id": "a", "name": "ABC", "short": "ABC", "count": 1], "editing": NSNull()])
        XCTAssertNil(r.store.inputSource, "只有一种输入法时不出这个键")
    }

    private func keys(_ r: Rig) -> [String] {
        r.inputs("input.key").map { "\($0["code"]!)\($0["down"] as! Bool ? "v" : "^")\(($0["mods"] as! [String]).joined())\($0["rep"] as! Bool ? "r" : "")" }
    }
    func testFlick() {
        let r = rig(follow: false)
        r.store.flickDown("1", symbol: "!"); XCTAssertEqual(keys(r), [])
        XCTAssertTrue(r.store.flickUp("1")); XCTAssertEqual(keys(r), ["18vshift", "18^shift"])
        XCTAssertFalse(r.store.flickUp("1"))
    }
    func testFlickTapHoldAndOrder() {
        var r = rig(follow: false)
        r.store.flickDown("q", symbol: "`"); r.store.keyUp("q"); XCTAssertEqual(keys(r), ["12v", "12^"], "轻点")
        r = rig(follow: false)
        r.store.flickDown("q", symbol: "`"); r.sched.advance(0.25); XCTAssertEqual(keys(r), ["12v"])
        XCTAssertFalse(r.store.flickUp("q"), "发过了就不改"); r.sched.advance(0.4); XCTAssertEqual(keys(r).last, "12vr", "按住照常重复")
        r = rig(follow: false)
        r.store.flickDown("q", symbol: "`"); r.store.flickDown("w", symbol: "="); r.store.keyUp("w"); r.store.keyUp("q")
        XCTAssertEqual(keys(r), ["12v", "13v", "13^", "12^"], "两个键叠着按，顺序不变")
        r = rig(follow: false)
        r.store.tapMod(.cmd); r.store.flickDown("c", symbol: ","); XCTAssertEqual(keys(r), ["8vcmd"], "快捷键不等")
        r = rig(follow: false)
        r.store.flickDown("q", symbol: "`"); r.store.releaseAll(); r.sched.advance(1); XCTAssertEqual(keys(r), [], "切页丢掉")
    }
}
