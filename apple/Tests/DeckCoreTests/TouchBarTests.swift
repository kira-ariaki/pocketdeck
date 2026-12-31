import XCTest
@testable import DeckCore

// §12 Touch Bar：DeckCore 侧的订阅、TBF1 帧、状态、重连重订、点按夹范围。用 CoreTests.swift 的 Rig / FakeTransport。
@MainActor
final class TouchBarTests: XCTestCase {
    static let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
    static func frame(_ body: Data = png) -> Data { Data("TBF1".utf8) + body }

    func testSubscribeAndFrameWritesPNG() {
        let r = Rig(); r.pairAndWelcome()
        XCTAssertNil(r.store.touchBarPNG)
        XCTAssertNil(r.store.touchBarState)
        r.store.subscribeTouchBar(true)
        XCTAssertEqual(r.inputs("touchbar.subscribe").count, 1)
        XCTAssertEqual(r.inputs("touchbar.subscribe").last?["on"] as? Bool, true)
        r.ws.recv(["type": "touchbar.status", "state": "live"])
        XCTAssertEqual(r.store.touchBarState, "live")
        r.ws.recvData(Self.frame())
        XCTAssertEqual(r.store.touchBarPNG, Self.png)
        // 新帧覆盖旧帧
        let png2 = Self.png + Data([9])
        r.ws.recvData(Self.frame(png2))
        XCTAssertEqual(r.store.touchBarPNG, png2)
    }

    func testFailedStatus() {
        let r = Rig(); r.pairAndWelcome()
        r.store.subscribeTouchBar(true)
        r.ws.recv(["type": "touchbar.status", "state": "failed", "error": "symbol missing: X"])
        XCTAssertEqual(r.store.touchBarState, "failed: symbol missing: X")
    }

    func testUnsubscribedIgnoresFramesAndClears() {
        let r = Rig(); r.pairAndWelcome()
        r.ws.recvData(Self.frame())
        r.ws.recv(["type": "touchbar.status", "state": "live"])
        XCTAssertNil(r.store.touchBarPNG, "没订阅不该写帧")
        XCTAssertNil(r.store.touchBarState, "没订阅不该写状态")
        r.store.subscribeTouchBar(true)
        r.ws.recvData(Self.frame())
        r.ws.recv(["type": "touchbar.status", "state": "live"])
        XCTAssertNotNil(r.store.touchBarPNG)
        r.store.subscribeTouchBar(false)
        XCTAssertEqual(r.inputs("touchbar.subscribe").last?["on"] as? Bool, false)
        XCTAssertNil(r.store.touchBarPNG)
        XCTAssertNil(r.store.touchBarState)
        r.ws.recvData(Self.frame())
        XCTAssertNil(r.store.touchBarPNG)
    }

    func testNonTBF1BinaryIsText() {
        let r = Rig(); r.pairAndWelcome()
        r.store.subscribeTouchBar(true)
        // 非 TBF1 的二进制帧照旧当 UTF-8 文本：一条 sys 消息应该生效，且不当成画面
        let sys = #"{"type":"sys","cpu":0.5,"mem_used":1,"mem_total":2,"battery":null,"temp":null,"ts":1}"#
        r.ws.recvData(Data(sys.utf8))
        XCTAssertEqual(r.store.sys?.cpu, 0.5)
        XCTAssertNil(r.store.touchBarPNG)
        // 不足 4 字节、前缀差一点的也不是画面
        r.ws.recvData(Data("TBF".utf8))
        r.ws.recvData(Data("TBF2xxxx".utf8))
        XCTAssertNil(r.store.touchBarPNG)
    }

    func testFrameBeforeAuthIgnored() {
        let r = Rig()
        r.store.subscribeTouchBar(true)            // 还没连：记住，不发
        r.store.handle(url: Rig.link)
        r.ws.open()
        r.ws.recvData(Self.frame())                // 鉴权前的画面不收
        XCTAssertNil(r.store.touchBarPNG)
        XCTAssertEqual(r.inputs("touchbar.subscribe").count, 0)
        r.ws.recv(["type": "pair.pending"])
        r.ws.recv(["type": "pair.ok", "device_id": "d_1", "token": "tok", "scopes": ["input"]])
        r.ws.recv(Rig.welcome)
        XCTAssertEqual(r.inputs("touchbar.subscribe").count, 1, "welcome 之后应当补订")
    }

    func testResubscribeAfterReconnect() {
        let r = Rig(); r.pairAndWelcome()
        r.store.subscribeTouchBar(true)
        r.ws.recvData(Self.frame())
        let first = r.ws
        XCTAssertEqual(first.sent.filter { $0["type"] as? String == "touchbar.subscribe" }.count, 1)
        r.ws.drop(1006); r.sched.advance(0.5)
        XCTAssertFalse(r.ws === first, "应当新建连接")
        r.ws.open()
        XCTAssertEqual(r.inputs("touchbar.subscribe").count, 0, "welcome 之前不发")
        r.ws.recv(Rig.welcome)
        XCTAssertEqual(r.inputs("touchbar.subscribe").count, 1)
        XCTAssertEqual(r.inputs("touchbar.subscribe").last?["on"] as? Bool, true)
        // 新连接的帧照常写入
        let png2 = Self.png + Data([7])
        r.ws.recvData(Self.frame(png2))
        XCTAssertEqual(r.store.touchBarPNG, png2)
        // 退订后再重连：不再重订
        r.store.subscribeTouchBar(false)
        r.ws.drop(1006); r.sched.advance(0.5); r.ws.open(); r.ws.recv(Rig.welcome)
        XCTAssertEqual(r.inputs("touchbar.subscribe").count, 0)
    }

    func testOldConnectionFramesIgnored() {
        let r = Rig(); r.pairAndWelcome()
        r.store.subscribeTouchBar(true)
        let old = r.ws
        old.drop(1006); r.sched.advance(0.5)
        old.recvData(Self.frame())                 // 旧连接的回调已经不认
        XCTAssertNil(r.store.touchBarPNG)
    }

    func testTouchClampedAndSent() {
        let r = Rig(); r.pairAndWelcome()
        r.store.touchBar(x: -5, y: -3, down: true)
        r.store.touchBar(x: 9999, y: 99, down: true)
        r.store.touchBar(x: 1666.5, y: 30, down: false)
        r.store.touchBar(x: .nan, y: 1, down: true)       // 非有限值不发
        let t = r.inputs("touchbar.touch")
        XCTAssertEqual(t.count, 3)
        XCTAssertEqual(t.map { $0["x"] as? Double }, [0, 2170, 1666.5])
        XCTAssertEqual(t.map { $0["y"] as? Double }, [0, 60, 30])
        XCTAssertEqual(t.map { $0["down"] as? Bool }, [true, true, false])
        // 带 seq / ts（§2 输入消息）
        XCTAssertNotNil(t[0]["seq"]); XCTAssertNotNil(t[0]["ts"])
        let seqs = t.compactMap { WireCodec.int($0["seq"]) }
        XCTAssertEqual(seqs, seqs.sorted())
        XCTAssertEqual(Set(seqs).count, 3)
    }

    func testTouchNotBlockedByLease() {
        let r = Rig(); r.pairAndWelcome()
        r.ws.recv(["type": "lease", "held": false, "by_other": true])
        r.store.touchBar(x: 10, y: 10, down: true)
        XCTAssertEqual(r.inputs("touchbar.touch").count, 1)
    }

    func testUnpairClears() {
        let r = Rig(); r.pairAndWelcome()
        r.store.subscribeTouchBar(true)
        r.ws.recvData(Self.frame())
        r.ws.recv(["type": "touchbar.status", "state": "live"])
        r.store.unpair()
        XCTAssertNil(r.store.touchBarPNG)
        XCTAssertNil(r.store.touchBarState)
    }
}
