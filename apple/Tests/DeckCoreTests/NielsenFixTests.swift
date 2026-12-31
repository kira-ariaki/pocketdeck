// 尼尔森走查修复的回归测试：静默断线（1.1）、断线丢字（3.1）、动作结果与非致命错误（1.3、9）、
// 配对失败原因（9）、修饰键锁定不跨页（3.3）。
import XCTest
@testable import DeckCore

@MainActor
final class NielsenFixTests: XCTestCase {
    /// 回一个最新 ping 的 pong
    func pongLast(_ r: Rig) {
        guard let ts = r.inputs("ping").last?["ts"] else { return }
        r.ws.recv(["type": "pong", "ts": ts, "host_ts": 1])
    }

    // 1.1：连接没断但 pong 不回（Wi-Fi 静默掉线 / Mac 卡住）→ 6 秒内进入「重新连接中」并重连
    func testSilentDropDetectedWithin6s() {
        let r = Rig(); r.pairAndWelcome()
        XCTAssertEqual(r.store.conn, .connected)
        let first = r.ws
        var lostAt: Double? = nil
        for _ in 0..<60 {
            r.sched.advance(0.1)
            if r.store.conn != .connected { lostAt = r.sched.now; break }
        }
        let t = try? XCTUnwrap(lostAt, "pong 一直不回，6 秒内状态没变")
        XCTAssertLessThanOrEqual(t ?? 99, 6.0)
        if case .reconnecting = r.store.conn {} else { XCTFail("\(r.store.conn)") }
        XCTAssertTrue(first.closedByClient, "死连接要主动关掉")
        r.sched.advance(1)
        XCTAssertGreaterThan(r.transports.count, 1, "要发起重连")
    }

    // 1.1 对照：pong 正常回，长时间保持在线、不重连
    func testHealthyConnectionStaysOnline() {
        let r = Rig(); r.pairAndWelcome()
        for _ in 0..<300 { r.sched.advance(0.1); pongLast(r) }
        XCTAssertEqual(r.store.conn, .connected)
        XCTAssertEqual(r.transports.count, 1)
    }

    // 3.1：静默断线期间发送的文字，没等到 Host 确认就断了 → 退回 unsentText，并提示
    func testTextSentIntoDeadConnectionComesBack() {
        let r = Rig(); r.pairAndWelcome()
        r.sched.advance(0.5)
        r.store.typeText("你好 Mac")
        XCTAssertEqual(r.inputs("input.text").last?["s"] as? String, "你好 Mac")
        XCTAssertNil(r.store.unsentText, "刚发出时还在等确认")
        r.sched.advance(6)        // pong 一直不回
        XCTAssertNotEqual(r.store.conn, .connected)
        XCTAssertEqual(r.store.takeUnsentText(), "你好 Mac", "断线后文字要能找回")
        XCTAssertNil(r.store.unsentText)
        XCTAssertEqual(r.store.notice?.isError, true)
    }

    // 3.1 对照：Host 回了 pong（文字之后的那个 ping），文字算送到，断线后不再退回
    func testTextConfirmedByPongIsNotReturned() {
        let r = Rig(); r.pairAndWelcome()
        pongLast(r)
        r.store.typeText("abc")
        pongLast(r)
        r.ws.drop(1006)
        XCTAssertNil(r.store.unsentText)
    }

    // 3.1：离线时发送不清字、不发帧
    func testOfflineTypeKeepsText() {
        let r = Rig(); r.pairAndWelcome()
        r.ws.drop(1006)
        let before = r.ws.sent.count
        r.store.typeText("离线时打的")
        XCTAssertEqual(r.ws.sent.count, before)
        XCTAssertEqual(r.store.unsentText, "离线时打的")
        XCTAssertNotNil(r.store.notice)
    }

    // 1.3 + 9：动作发出后显示「进行中」，ok:false 时给出原因，ok:true 时安静清掉
    func testActionResultBusyAndFailureNotice() {
        let r = Rig(); r.pairAndWelcome()
        let item = Item(id: "lock", label: "锁屏", icon: nil, action: .system(op: "lock_screen"))
        r.store.invoke(item)
        XCTAssertTrue(r.store.busy.contains("lock"))
        let rid = r.inputs("action.invoke").last?["request_id"] as? String
        r.ws.recv(["type": "action.result", "request_id": rid as Any, "ok": false, "error": "forbidden"])
        XCTAssertFalse(r.store.busy.contains("lock"))
        let n = try? XCTUnwrap(r.store.notice)
        XCTAssertEqual(n?.isError, true)
        XCTAssertTrue(n?.text.contains("锁屏") ?? false, n?.text ?? "")
        XCTAssertFalse(n?.text.contains("forbidden") ?? true, "不露错误码")
        for _ in 0..<50 { r.sched.advance(0.1); pongLast(r) }
        XCTAssertNil(r.store.notice, "提示几秒后自己消失")

        let app = AppEntry(bundleID: "com.apple.Safari", name: "Safari", iconPNG: nil, running: false, active: false, pid: nil)
        r.store.launch(app)
        XCTAssertTrue(r.store.busy.contains("app:com.apple.Safari"))
        let rid2 = r.inputs("action.invoke").last?["request_id"] as? String
        r.ws.recv(["type": "action.result", "request_id": rid2 as Any, "ok": true])
        XCTAssertTrue(r.store.busy.isEmpty)
        XCTAssertNil(r.store.notice)
    }

    // 1.3：Host 一直不回 action.result，转圈 5 秒后自己停
    func testActionBusyTimesOut() {
        let r = Rig(); r.pairAndWelcome()
        r.store.invoke(Item(id: "x", label: "X", icon: nil, action: .shortcut(keys: ["cmd", "c"])))
        XCTAssertFalse(r.store.busy.isEmpty)
        for _ in 0..<60 { r.sched.advance(0.1); pongLast(r) }
        XCTAssertTrue(r.store.busy.isEmpty)
    }

    // 9：非致命 error（rate_limited / too_long / forbidden）给提示，连接不断
    func testNonFatalErrorsShowNotice() {
        for code in ["rate_limited", "too_long", "forbidden"] {
            let r = Rig(); r.pairAndWelcome()
            r.ws.recv(["type": "error", "code": code, "message": "x"])
            XCTAssertEqual(r.store.conn, .connected, code)
            XCTAssertNotNil(r.store.notice, code)
        }
        // lease_held 不弹：顶栏已经常驻提示
        let r = Rig(); r.pairAndWelcome()
        r.ws.recv(["type": "error", "code": "lease_held", "message": "x", "ref_seq": 3])
        XCTAssertNil(r.store.notice)
    }

    // 9：配对被拒 / 码作废 / 超时 / 被撤销 → 回到配对页时带原因和下一步
    func testFatalErrorsExplainWhy() {
        let want = ["pair_denied": "denied", "pair_code_invalid": "expired", "pair_timeout": "60 seconds", "revoked": "removed"]
        for (code, word) in want {
            let r = Rig(); r.pairAndWelcome()
            r.ws.recv(["type": "error", "code": code, "message": "x"])
            r.ws.drop(4003)
            guard case .failed(let reason) = r.store.conn else { XCTFail("\(code): \(r.store.conn)"); continue }
            XCTAssertTrue(reason.contains(word), "\(code): \(reason)")
            XCTAssertTrue(reason.contains("Pair New Device"), "\(code) 要说怎么重新配对：\(reason)")
            XCTAssertNil(r.store.pairedHostName)
        }
    }

    // 3.3：修饰键锁定在切页（releaseAll）时解除
    func testLockedModClearedOnPageSwitch() {
        let r = Rig(); r.pairAndWelcome()
        r.store.tapMod(.cmd); r.sched.advance(0.1); r.store.tapMod(.cmd)
        XCTAssertEqual(r.store.mods[.cmd], .lock)
        r.store.releaseAll()
        XCTAssertEqual(r.store.mods[.cmd], .off)
    }

    // 10：手势说明表覆盖所有隐藏操作
    func testGestureHelpCoversHiddenGestures() {
        let all = DeckStore.gestureHelp.map { $0.how + $0.does }.joined()
        for w in ["Tap with two fingers", "Right click", "Long-press", "Drag lock", "Double-tap", "Locks"] { XCTAssertTrue(all.contains(w), w) }
    }
}
