import XCTest
@testable import PocketDeckCore

final class CoreLogicTests: XCTestCase {
    // MARK: 按键状态与释放

    func testKeyStateAndRelease() {
        var s = DeviceInputState()
        XCTAssertTrue(s.isEmpty)
        s.applyKey(code: 56, down: true)
        s.applyKey(code: 0, down: true)
        s.applyKey(code: 0, down: true)     // 自动重复不重复记
        s.applyButton("right", down: true)
        s.applyScroll(phase: "b")
        s.applyGesture("rot", phase: "c")
        s.applyGesture("mag", phase: "b")
        s.applyGesture("smart", phase: nil)
        XCTAssertEqual(s.json["keys"] as? [Int], [0, 56])
        XCTAssertEqual(s.json["scroll"] as? String, "finger")
        XCTAssertEqual(s.json["gestures"] as? [String], ["mag", "rot"])
        let rel = s.releaseEvents()
        XCTAssertEqual(rel.map { $0.0 }, ["key", "key", "button", "scroll", "gesture", "gesture"])
        XCTAssertEqual(rel[0].1["code"] as? Int, 0)
        XCTAssertEqual(rel[1].1["code"] as? Int, 56)
        XCTAssertEqual(rel[0].1["mods"] as? [String], [])
        XCTAssertEqual(rel[0].1["release"] as? Bool, true)
        XCTAssertEqual(rel[3].1["phase"] as? String, "e")
        XCTAssertEqual(rel[4].1["g"] as? String, "mag")
    }

    func testScrollPhases() {
        var s = DeviceInputState()
        s.applyScroll(phase: nil); XCTAssertNil(s.scroll)
        s.applyScroll(phase: "c"); XCTAssertEqual(s.scroll, "finger")
        s.applyScroll(phase: "mb"); XCTAssertEqual(s.scroll, "momentum")
        XCTAssertEqual(s.releaseEvents().first?.1["phase"] as? String, "me")
        s.applyScroll(phase: "e"); XCTAssertEqual(s.scroll, "momentum", "手指收尾不结束惯性")
        s.applyScroll(phase: "me"); XCTAssertNil(s.scroll)
        XCTAssertTrue(s.releaseEvents().isEmpty)
    }

    func testKeyUpClearsState() {
        var s = DeviceInputState()
        s.applyKey(code: 12, down: true)
        s.applyKey(code: 12, down: false)
        s.applyButton("left", down: true)
        XCTAssertEqual(s.drag, "left")
        s.applyButton("left", down: false)
        XCTAssertTrue(s.isEmpty)
        XCTAssertNil(s.drag)
    }

    // MARK: 连击数

    func testClickCounting() {
        var c = ClickTracker()
        XCTAssertEqual(c.down("left", at: 0, fresh: false), 1)
        XCTAssertEqual(c.up("left"), 1)
        XCTAssertEqual(c.down("left", at: 0.3, fresh: false), 2)
        XCTAssertEqual(c.up("left"), 2)
        c.moved(dx: 3, dy: 4)                // 5 点，未超 6
        XCTAssertEqual(c.down("left", at: 0.6, fresh: false), 3)
        XCTAssertEqual(c.down("left", at: 1.01, fresh: false), 1, "距上次按下 > 0.4 秒")
        XCTAssertEqual(c.down("left", at: 1.2, fresh: true), 1, "fresh 强制 1")
        c.moved(dx: 6.1, dy: 0)
        XCTAssertEqual(c.down("left", at: 1.3, fresh: false), 1, "移动 > 6 点")
        XCTAssertEqual(c.down("right", at: 1.4, fresh: false), 1, "换键重计")
        XCTAssertEqual(c.down("left", at: 1.5, fresh: false), 1, "换回来也重计")
    }

    // MARK: request_id 去重

    func testDedup() {
        var d = DedupCache(ttl: 60)
        let r: JSONObject = ["type": "action.result", "request_id": "r1", "ok": true]
        XCTAssertNil(d.lookup(device: "d_a", rid: "r1", now: 0))
        d.store(device: "d_a", rid: "r1", result: r, now: 0)
        XCTAssertEqual(d.lookup(device: "d_a", rid: "r1", now: 59.9)?["request_id"] as? String, "r1")
        XCTAssertNil(d.lookup(device: "d_b", rid: "r1", now: 1), "按设备隔离")
        XCTAssertNil(d.lookup(device: "d_a", rid: "r1", now: 60), "60 秒后过期")
        d.store(device: "d_a", rid: "r2", result: r, now: 0)
        d.forget(device: "d_a")
        XCTAssertNil(d.lookup(device: "d_a", rid: "r2", now: 1))
    }

    // MARK: 限流计数

    func testSlidingWindowLimiter() {
        var l = SlidingWindowLimiter(limit: 600, window: 1.0)
        for i in 0..<600 { XCTAssertTrue(l.allow(now: Double(i) * 0.001)) }
        XCTAssertFalse(l.allow(now: 0.6))
        XCTAssertFalse(l.allow(now: 0.999))
        // 1.0 时第一条（t=0）滑出窗口，放行一条
        XCTAssertTrue(l.allow(now: 1.0))
        XCTAssertFalse(l.allow(now: 1.0))
        XCTAssertTrue(l.allow(now: 1.0015))
        XCTAssertEqual(l.inWindow, 600)
    }

    func testSlidingWindowNotWallClockAligned() {
        // 固定窗口会在 0.99→1.01 之间放行 1200 条；滑动窗口不会
        var l = SlidingWindowLimiter(limit: 600, window: 1.0)
        var ok = 0
        for i in 0..<600 { if l.allow(now: 0.99 + Double(i) * 1e-6) { ok += 1 } }
        for i in 0..<600 { if l.allow(now: 1.01 + Double(i) * 1e-6) { ok += 1 } }
        XCTAssertEqual(ok, 600)
    }

    func testDroppedMessagesDontCount() {
        var l = SlidingWindowLimiter(limit: 2, window: 1.0)
        XCTAssertTrue(l.allow(now: 0)); XCTAssertTrue(l.allow(now: 0.5))
        for _ in 0..<100 { XCTAssertFalse(l.allow(now: 0.9)) }
        XCTAssertTrue(l.allow(now: 1.0))
    }

    func testThrottle() {
        var t = Throttle(interval: 2)
        XCTAssertTrue(t.fire(now: 10))
        XCTAssertFalse(t.fire(now: 11.9))
        XCTAssertTrue(t.fire(now: 12))
    }

    func testAuthFailTracker() {
        var a = AuthFailTracker()
        for i in 0..<9 { a.recordFailure("1.2.3.4", now: Double(i)) }
        XCTAssertFalse(a.isBlocked("1.2.3.4", now: 9))
        a.recordFailure("1.2.3.4", now: 9)
        XCTAssertTrue(a.isBlocked("1.2.3.4", now: 9))
        XCTAssertTrue(a.isBlocked("1.2.3.4", now: 68.9))
        XCTAssertFalse(a.isBlocked("1.2.3.4", now: 69))
        XCTAssertFalse(a.isBlocked("5.6.7.8", now: 10))
        var b = AuthFailTracker()
        for i in 0..<9 { b.recordFailure("x", now: Double(i)) }
        b.recordFailure("x", now: 61)   // 前面几次已滑出 60 秒窗口
        XCTAssertFalse(b.isBlocked("x", now: 61))
    }

    // MARK: 杂项

    func testBase32AndTokens() {
        let c = base32Lower(randomBytes(16))
        XCTAssertEqual(c.count, 26)
        XCTAssertTrue(c.allSatisfy { "abcdefghijklmnopqrstuvwxyz234567".contains($0) })
        XCTAssertEqual(base32Lower(Array("foobar".utf8)), "mzxw6ytboi")
        XCTAssertEqual(base64url(randomBytes(32)).count, 43)
        XCTAssertEqual(sha256Hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertTrue(constantTimeEqual(Array("abc".utf8), Array("abc".utf8)))
        XCTAssertFalse(constantTimeEqual(Array("abc".utf8), Array("abd".utf8)))
        XCTAssertFalse(constantTimeEqual(Array("abc".utf8), Array("abcd".utf8)))
    }

    func testHostnameList() {
        let names: Set<String> = ["192.0.2.10", "localhost", "127.0.0.1", "mac.local"]
        XCTAssertTrue(PDHost.hostnameInList(hostHeader: "192.0.2.10:8470", names: names))
        XCTAssertTrue(PDHost.hostnameInList(hostHeader: "Mac.local:8470", names: names))
        XCTAssertTrue(PDHost.hostnameInList(hostHeader: "localhost", names: names))
        XCTAssertFalse(PDHost.hostnameInList(hostHeader: "evil.com:8470", names: names))
        XCTAssertFalse(PDHost.hostnameInList(hostHeader: "192.0.2.10:84x0", names: names))
        XCTAssertFalse(PDHost.hostnameInList(hostHeader: "[::1]:8470", names: names))
    }
}

// 尼尔森走查修复：首页（X1）与设备列表文字（5）
final class NielsenHostTests: XCTestCase {
    func testPairingIsHiddenByDefault() {
        XCTAssertFalse(Config.fromEnvironment([:]).pairing)
        XCTAssertTrue(Config.fromEnvironment(["PD_PAIRING": "1"]).pairing)
    }

    func testLandingPage() {
        XCTAssertTrue(HTTP.landingPage.contains("PocketDeck is running"))
        XCTAssertFalse(HTTP.landingPage.contains("iPhone"), "no phone app is published")
        XCTAssertFalse(HTTP.landingPage.contains("<script"))
    }

    func testDeviceSeenText() {
        let now: Int64 = 1_000_000_000_000
        XCTAssertEqual(deviceSeenText(online: true, lastSeenMs: 0, nowMs: now), "online")
        XCTAssertEqual(deviceSeenText(online: false, lastSeenMs: 0, nowMs: now), "never connected")
        XCTAssertEqual(deviceSeenText(online: false, lastSeenMs: now - 30_000, nowMs: now), "online just now")
        XCTAssertEqual(deviceSeenText(online: false, lastSeenMs: now - 5 * 60_000, nowMs: now), "online 5 min ago")
        XCTAssertEqual(deviceSeenText(online: false, lastSeenMs: now - 3 * 3_600_000, nowMs: now), "online 3 h ago")
        XCTAssertEqual(deviceSeenText(online: false, lastSeenMs: now - 2 * 86_400_000, nowMs: now), "online 2 d ago")
    }
}
