import XCTest
@testable import DeckCore

@MainActor
final class SessionTests: XCTestCase {
    func testPairingFlowHelloAndKeychain() throws {
        let r = Rig()
        XCTAssertEqual(r.store.conn, .unpaired)
        r.store.setScreen(w: 669, h: 951, scale: 3, maxTouch: 5)
        r.store.handle(url: Rig.link)
        XCTAssertEqual(r.store.conn, .pairing)
        XCTAssertEqual(r.ws.target, Session.Target(host: "192.0.2.10:48470", fp: String(repeating: "ab", count: 32)))
        r.ws.open()
        let hello = try XCTUnwrap(r.ws.sent.first)
        XCTAssertEqual(hello["type"] as? String, "hello")
        XCTAssertEqual(hello["proto"] as? Int, 1)
        XCTAssertEqual(hello["pair_code"] as? String, "abcdefghijklmnopqrstuvwxyz")
        XCTAssertNil(hello["token"])
        XCTAssertEqual(hello["client"] as? [String: String], ["name": "iPhone", "platform": "ios", "ua": "PocketDeck/0.2"])
        let sc = try XCTUnwrap(hello["screen"] as? [String: Any])
        XCTAssertEqual(sc["w"] as? Int, 669); XCTAssertEqual(sc["h"] as? Int, 951)
        XCTAssertEqual(sc["orientation"] as? String, "portrait"); XCTAssertEqual(sc["max_touch"] as? Int, 5)
        r.ws.recv(["type": "pair.pending"])
        guard case .awaitingApproval = r.store.conn else { return XCTFail("\(r.store.conn)") }
        r.ws.recv(["type": "pair.ok", "device_id": "d_1", "token": "tok", "scopes": ["input"]])
        XCTAssertEqual(r.creds.value?.deviceID, "d_1")
        XCTAssertEqual(r.creds.value?.token, "tok")
        XCTAssertEqual(r.creds.value?.host, "192.0.2.10:48470")
        XCTAssertEqual(r.creds.value?.fp, String(repeating: "ab", count: 32))
        r.ws.recv(Rig.welcome)
        XCTAssertEqual(r.store.conn, .connected)
        XCTAssertEqual(r.store.host?.name, "我的 Mac")
        XCTAssertEqual(r.store.pairedHostName, "我的 Mac")
        XCTAssertEqual(r.creds.value?.hostName, "我的 Mac")
        XCTAssertEqual(r.ws.types.suffix(2), ["ping", "kbd.subscribe"], "welcome 后立刻 ping，再订键盘状态（§14）")
    }

    func testLandscapeOrientation() {
        let r = Rig()
        r.store.setScreen(w: 951, h: 669, scale: 3, maxTouch: 5)
        r.store.handle(url: Rig.link); r.ws.open()
        XCTAssertEqual((r.ws.sent[0]["screen"] as? [String: Any])?["orientation"] as? String, "landscape")
    }

    func testStoredTokenHello() {
        let r = Rig(creds: Credentials(host: "10.0.0.2:8470", fp: nil, deviceID: "d_9", token: "secret", hostName: "M"),
                    platform: "macos")
        XCTAssertEqual(r.store.conn, .connecting)
        XCTAssertEqual(r.store.pairedHostName, "M")
        r.store.setActive(true)
        XCTAssertEqual(r.ws.target, Session.Target(host: "10.0.0.2:8470", fp: nil))
        r.ws.open()
        XCTAssertEqual(r.ws.sent[0]["device_id"] as? String, "d_9")
        XCTAssertEqual(r.ws.sent[0]["token"] as? String, "secret")
        XCTAssertNil(r.ws.sent[0]["pair_code"])
        XCTAssertEqual((r.ws.sent[0]["client"] as? [String: String])?["platform"], "macos")
    }

    func testPingEvery2sAndRtt() {
        let r = Rig(); r.pairAndWelcome()
        XCTAssertEqual(r.inputs("ping").count, 1)
        let ts = r.inputs("ping")[0]["ts"] as! Double
        r.wall += 12
        r.ws.recv(["type": "pong", "ts": ts, "host_ts": 1])
        XCTAssertEqual(r.store.rttMs, 12)
        r.sched.advance(1.99); XCTAssertEqual(r.inputs("ping").count, 1)
        r.sched.advance(0.01); XCTAssertEqual(r.inputs("ping").count, 2)
        // pong 照常回才保持在线（不回见 NielsenFixTests.testSilentDropDetectedWithin6s）
        for _ in 0..<2 { r.ws.recv(["type": "pong", "ts": r.inputs("ping").last!["ts"]!, "host_ts": 1]); r.sched.advance(2) }
        XCTAssertEqual(r.inputs("ping").count, 4)
    }

    func testSeqTsOnInputAndAction() {
        let r = Rig(); r.pairAndWelcome()
        r.store.keyDown("a"); r.store.keyUp("a")
        r.store.typeText("x")
        r.store.invoke(Item(id: "i", label: "", icon: nil, action: .shortcut(keys: ["cmd", "c"])))
        r.store.launch(AppEntry(bundleID: "com.apple.Safari", name: "S", iconPNG: nil, running: false, active: false, pid: nil))
        let ins = r.ws.sent.filter { ["input.key", "input.text", "action.invoke"].contains($0["type"] as? String) }
        XCTAssertEqual(ins.map { $0["seq"] as? Int }, [1, 2, 3, 4, 5])
        XCTAssert(ins.allSatisfy { ($0["ts"] as? Double) == r.wall })
        let acts = r.inputs("action.invoke")
        let a0 = acts[0]["action"] as? [String: Any]
        XCTAssertEqual(a0?["type"] as? String, "shortcut")
        XCTAssertEqual(a0?["keys"] as? [String], ["cmd", "c"])
        XCTAssertEqual(acts[1]["action"] as? [String: String], ["type": "launch", "bundle_id": "com.apple.Safari"])
        let ids = acts.compactMap { $0["request_id"] as? String }
        XCTAssertEqual(ids.count, 2); XCTAssertNotEqual(ids[0], ids[1])
        XCTAssert(ids.allSatisfy { $0.hasPrefix("r_") && $0.count > 10 })
        // ping 不带 seq
        XCTAssertNil(r.inputs("ping")[0]["seq"])
    }

    func testSeqResetsPerConnection() {
        let r = Rig(); r.pairAndWelcome()
        r.store.typeText("a"); r.store.typeText("b")
        r.ws.drop(1006)
        r.sched.advance(0.5)
        r.ws.open(); r.ws.recv(Rig.welcome)
        r.store.typeText("c")
        XCTAssertEqual(r.inputs("input.text").map { $0["seq"] as? Int }, [1])
    }

    func testPointerMessagesFromTrackpad() {
        let r = Rig(); r.pairAndWelcome()
        r.store.touchDown(id: 1, x: 100, y: 100, t: 10)
        r.store.touchUp(id: 1, t: 10.05, cancelled: false)
        let p = r.inputs("input.pointer")
        XCTAssertEqual(p.count, 2)
        XCTAssertEqual(p[0]["ev"] as? String, "button"); XCTAssertEqual(p[0]["button"] as? String, "left")
        XCTAssertEqual(p[0]["down"] as? Bool, true); XCTAssertEqual(p[0]["fresh"] as? Bool, false)
        XCTAssertEqual(p.map { $0["seq"] as? Int }, [1, 2])
    }

    // 20-pad.spec「下方左键 / 右键按下即按下」
    func testBottomButtonsPressAndRelease() {
        let r = Rig(); r.pairAndWelcome()
        r.store.pointerButton(right: false, down: true)
        r.store.pointerButton(right: false, down: false)
        r.store.pointerButton(right: true, down: true)
        r.store.pointerButton(right: true, down: false)
        let p = r.inputs("input.pointer")
        XCTAssertEqual(p.map { $0["button"] as? String }, ["left", "left", "right", "right"])
        XCTAssertEqual(p.map { $0["down"] as? Bool }, [true, false, true, false])
        XCTAssertEqual(p.map { $0["fresh"] as? Bool }, [false, false, false, false])
        r.ws.recv(["type": "lease", "held": false, "by_other": true])
        r.store.pointerButton(right: false, down: true)
        XCTAssertEqual(r.inputs("input.pointer").count, 4, "租约被占时不发")
    }

    func testClientName() {
        let r = Rig()
        r.store.setClientName("我的 iPhone")
        r.store.handle(url: Rig.link); r.ws.open()
        XCTAssertEqual((r.ws.sent[0]["client"] as? [String: String])?["name"], "我的 iPhone")
    }

    // 20-pad.spec 第 18 条：另一台设备持有租约时指针消息不发
    func testLeaseByOtherBlocksPointer() {
        let r = Rig(); r.pairAndWelcome()
        r.ws.recv(["type": "lease", "held": false, "by_other": true])
        XCTAssertEqual(r.store.lease, Lease(held: false, byOther: true))
        r.store.touchDown(id: 1, x: 100, y: 100, t: 10)
        r.store.touchMove(id: 1, x: 150, y: 100, t: 10.05)
        r.store.touchUp(id: 1, t: 10.1, cancelled: false)
        r.store.touchDown(id: 2, x: 100, y: 100, t: 11); r.store.touchUp(id: 2, t: 11.05, cancelled: false)
        XCTAssertEqual(r.inputs("input.pointer").count, 0)
        r.store.keyDown("a"); r.store.keyUp("a")
        XCTAssertEqual(r.inputs("input.key").count, 2, "键盘不受租约限制")
        r.ws.recv(["type": "lease", "held": false, "by_other": false])
        r.store.touchDown(id: 3, x: 100, y: 100, t: 12); r.store.touchUp(id: 3, t: 12.05, cancelled: false)
        XCTAssertEqual(r.inputs("input.pointer").count, 2)
    }

    func testBackoffSequence() {
        let r = Rig(); r.pairAndWelcome()
        var delays: [Double] = []
        for _ in 0..<7 {
            r.ws.drop(1006)
            delays.append(r.sched.pendingDelays.filter { $0 < 9 }.min()!)
            let n = r.transports.count
            r.sched.advance(delays.last!)
            XCTAssertEqual(r.transports.count, n + 1)
        }
        XCTAssertEqual(delays, [0.5, 1, 2, 4, 8, 8, 8])
        if case .reconnecting = r.store.conn {} else { XCTFail("\(r.store.conn)") }
        // 连上后退避清零
        r.ws.open(); r.ws.recv(Rig.welcome)
        r.ws.drop(nil)
        XCTAssertEqual(r.sched.pendingDelays.filter { $0 < 9 }.min(), 0.5)
    }

    func testBackgroundReleasesThenDisconnects_foregroundReconnectsImmediately() {
        let r = Rig(); r.pairAndWelcome()
        let ws1 = r.ws
        r.store.setActive(false)
        XCTAssertEqual(ws1.types.last, "input.release_all")
        XCTAssertTrue(ws1.closedByClient)
        r.sched.advance(30)
        XCTAssertEqual(r.transports.count, 1, "后台不重连")
        r.store.setActive(true)
        XCTAssertEqual(r.transports.count, 2, "回前台立即连")
        r.ws.open()
        XCTAssertEqual(r.ws.sent[0]["token"] as? String, "tok")
    }

    func testBackgroundDuringPairing() {
        // 码已发出、等 Mac 点允许时进后台：码已作废，回配对页重扫
        let r = Rig()
        r.store.handle(url: Rig.link); r.ws.open(); r.ws.recv(["type": "pair.pending"])
        r.store.setActive(false)
        if case .failed = r.store.conn {} else { XCTFail("\(r.store.conn)") }
        XCTAssertTrue(r.ws.closedByClient)
        r.store.setActive(true)
        XCTAssertEqual(r.transports.count, 1, "没有可用的码也没有钥匙串，不连")
        // 扫完码还没连上就进后台：码没发出去，回前台接着用
        let r2 = Rig()
        r2.store.handle(url: Rig.link)
        r2.store.setActive(false)
        XCTAssertEqual(r2.store.conn, .pairing)
        r2.store.setActive(true)
        XCTAssertEqual(r2.transports.count, 2)
        r2.ws.open()
        XCTAssertEqual(r2.ws.sent[0]["pair_code"] as? String, "abcdefghijklmnopqrstuvwxyz")
    }

    func testScanThenForegroundDoesNotRestartConnection() {
        // App 冷启动由扫码唤起：handle(url:) 与 setActive(true) 几乎同时到，不能把刚发起的配对连接打断
        let r = Rig()
        r.store.handle(url: Rig.link)
        r.store.setActive(true)
        XCTAssertEqual(r.transports.count, 1)
        XCTAssertFalse(r.ws.closedByClient)
    }

    func testPairingDropBeforeOkIsNotRetried() {
        let r = Rig()
        r.store.handle(url: Rig.link); r.ws.open(); r.ws.recv(["type": "pair.pending"])
        r.ws.drop(nil)
        if case .failed = r.store.conn {} else { XCTFail("\(r.store.conn)") }
        r.sched.advance(30)
        XCTAssertEqual(r.transports.count, 1)
    }

    func testFatalErrorsClearKeychain() {
        for code in ["auth_failed", "revoked", "pair_denied", "pair_code_invalid", "pair_timeout", "need_pair"] {
            let r = Rig(); r.pairAndWelcome()
            XCTAssertNotNil(r.creds.value)
            r.ws.recv(["type": "error", "code": code, "message": "x"])
            r.ws.drop(4003)
            XCTAssertNil(r.creds.value, code)
            // 回配对页，并说明原因（NielsenFixTests.testFatalErrorsExplainWhy 查文案）
            if case .failed = r.store.conn {} else { XCTFail("\(code): \(r.store.conn)") }
            XCTAssertNil(r.store.pairedHostName)
            r.sched.advance(30)
            XCTAssertEqual(r.transports.count, 1, "\(code) 之后不重连")
        }
    }

    func testNonFatalErrorKeepsConnection() {
        let r = Rig(); r.pairAndWelcome()
        r.ws.recv(["type": "error", "code": "lease_held", "message": "x", "ref_seq": 3])
        XCTAssertEqual(r.store.conn, .connected)
        XCTAssertNotNil(r.creds.value)
    }

    func testClose4003WithoutErrorIsFatal() {
        let r = Rig(); r.pairAndWelcome()
        r.ws.drop(4003)
        XCTAssertNil(r.creds.value)
        if case .failed = r.store.conn {} else { XCTFail("\(r.store.conn)") }
        XCTAssertNil(r.store.pairedHostName)
    }

    func testPanelPatchAndResync() {
        let r = Rig(); r.pairAndWelcome(rev: 7)
        XCTAssertEqual(r.store.context?.bundleID, "com.apple.Terminal")
        XCTAssertEqual(r.store.deck?.id, "terminal")
        r.ws.recv(["type": "panel.patch", "rev": 8, "base_rev": 7, "set": [
            "context": ["bundle_id": "com.apple.Safari", "name": "Safari"],
            "strip": [["id": "b.back", "label": "后退", "icon": "arrow-left", "action": ["type": "shortcut", "keys": ["cmd", "["]]]],
        ]])
        XCTAssertEqual(r.store.context, AppContext(bundleID: "com.apple.Safari", name: "Safari"))
        XCTAssertEqual(r.store.strip, [Item(id: "b.back", label: "后退", icon: "arrow-left", action: .shortcut(keys: ["cmd", "["]))])
        XCTAssertEqual(r.store.deck?.id, "terminal", "没列出的键不动")
        XCTAssertEqual(r.inputs("panel.resync").count, 0)
        // rev 跳了：base_rev 9 ≠ 8
        r.ws.recv(["type": "panel.patch", "rev": 10, "base_rev": 9, "set": ["context": ["bundle_id": "x", "name": "x"]]])
        XCTAssertEqual(r.inputs("panel.resync").count, 1)
        XCTAssertEqual(r.store.context?.bundleID, "com.apple.Safari", "不连续的 patch 不应用")
        XCTAssertNil(r.inputs("panel.resync")[0]["seq"])
        r.ws.recv(["type": "panel.snapshot", "rev": 10, "context": ["bundle_id": "y", "name": "Y"], "strip": [], "deck": NSNull(), "apps": ["favorites": [], "running": []]])
        XCTAssertEqual(r.store.context?.bundleID, "y")
        r.ws.recv(["type": "panel.patch", "rev": 11, "base_rev": 10, "set": ["deck": ["id": "d", "title": "D", "cols": 2, "rows": 1, "items": [
            ["id": "s", "label": "锁", "icon": NSNull(), "action": ["type": "system", "op": "lock_screen"]]]]]])
        XCTAssertEqual(r.store.deck, Deck(id: "d", title: "D", cols: 2, rows: 1, items: [Item(id: "s", label: "锁", icon: nil, action: .system(op: "lock_screen"))]))
        XCTAssertEqual(r.inputs("panel.resync").count, 1)
    }

    func testAppIconsDecodedOncePerBundle() {
        let r = Rig(); r.pairAndWelcome()
        let png = Data([0x89, 0x50, 0x4e, 0x47, 1, 2, 3])
        let url = "data:image/png;base64," + png.base64EncodedString()
        r.ws.recv(["type": "panel.patch", "rev": 8, "base_rev": 7, "set": ["apps": [
            "favorites": [["bundle_id": "a", "name": "A", "icon": url, "running": true, "active": false]],
            "running": [["bundle_id": "a", "name": "A", "icon": url, "pid": 12, "active": true]]]]])
        XCTAssertEqual(r.store.apps.favorites.first?.iconPNG, png)
        XCTAssertEqual(r.store.apps.running.first?.pid, 12)
        XCTAssertEqual(r.store.apps.running.first?.active, true)
        XCTAssertEqual(r.impl.iconDecodeCount, 1)
        // 再来一次同 bundle 不同图：用缓存
        r.ws.recv(["type": "panel.patch", "rev": 9, "base_rev": 8, "set": ["apps": [
            "favorites": [["bundle_id": "a", "name": "A", "icon": "data:image/png;base64,AAAA", "running": true, "active": false]], "running": []]]])
        XCTAssertEqual(r.store.apps.favorites.first?.iconPNG, png)
    }

    func testSysHostStatusAndSubscribe() {
        let r = Rig(); r.pairAndWelcome()
        r.store.subscribeSys(true)
        XCTAssertEqual(r.inputs("sys.subscribe").last?["on"] as? Bool, true)
        r.ws.recv(["type": "sys", "cpu": 0.18, "mem_used": 6.2e9, "mem_total": 6.4e10, "battery": ["pct": 82, "charging": false], "temp": NSNull(), "ts": 1])
        XCTAssertEqual(r.store.sys, SysReading(cpu: 0.18, memUsed: 6.2e9, memTotal: 6.4e10, batteryPct: 82, charging: false, temp: nil))
        r.ws.recv(["type": "host.status", "ax": false, "lan": true])
        XCTAssertFalse(r.store.axGranted)
        // 重连后自动重新订阅
        r.ws.drop(1006); r.sched.advance(0.5); r.ws.open(); r.ws.recv(Rig.welcome)
        XCTAssertEqual(r.inputs("sys.subscribe").count, 1)
    }

    func testReleaseAllResetsMods() {
        let r = Rig(); r.pairAndWelcome()
        r.store.tapMod(.cmd); r.sched.advance(0.1); r.store.tapMod(.cmd)
        XCTAssertEqual(r.store.mods[.cmd], .lock)
        r.store.releaseAll()
        XCTAssertEqual(r.ws.types.last, "input.release_all")
        XCTAssertEqual(r.store.mods[.cmd], .off)
    }

    func testUnpair() {
        let r = Rig(); r.pairAndWelcome()
        r.store.unpair()
        XCTAssertNil(r.creds.value)
        XCTAssertEqual(r.store.conn, .unpaired)
        XCTAssertTrue(r.ws.closedByClient)
        XCTAssertNil(r.store.host)
    }

    func testInvalidLinkDoesNotConnect() {
        let r = Rig()
        r.store.handle(url: URL(string: "pocketdeck://pair?h=x")!)
        XCTAssertTrue(r.transports.isEmpty)
        if case .failed = r.store.conn {} else { XCTFail() }
    }

    func testPairLinkOverridesStoredCreds() {
        let r = Rig(creds: Credentials(host: "10.0.0.2:8470", fp: nil, deviceID: "d_old", token: "old", hostName: nil))
        r.store.handle(url: Rig.link)
        r.ws.open()
        XCTAssertNotNil(r.ws.sent[0]["pair_code"])
        XCTAssertNil(r.ws.sent[0]["token"])
        XCTAssertEqual(r.ws.target.host, "192.0.2.10:48470")
    }

    func testDragLockFromStore() {
        let r = Rig(); r.pairAndWelcome()
        r.store.setDragLock(true)
        XCTAssertTrue(r.store.dragLocked)
        r.store.setDragLock(false)
        XCTAssertFalse(r.store.dragLocked)
        XCTAssertEqual(r.inputs("input.pointer").map { $0["down"] as? Bool }, [true, false])
    }
}
