import XCTest
@testable import PocketDeckCore

final class WebSocketTests: XCTestCase {
    func text(_ s: String) -> Data { WSEncoder.clientFrame(.text, Data(s.utf8)) }

    func testSingleMaskedText() {
        var d = WSDecoder()
        XCTAssertEqual(d.feed(text("hello")), [.text("hello")])
    }

    func testMaskIsApplied() {
        var d = WSDecoder()
        let f = WSEncoder.clientFrame(.text, Data("abcdef".utf8), mask: [0xde, 0xad, 0xbe, 0xef])
        XCTAssertNotEqual(Array(f.suffix(6)), Array("abcdef".utf8))
        XCTAssertEqual(d.feed(f), [.text("abcdef")])
    }

    func testByteByByteDelivery() {
        var d = WSDecoder()
        let f = text("{\"type\":\"ping\"}")
        var out = [WSEvent]()
        for b in f { out += d.feed(Data([b])) }
        XCTAssertEqual(out, [.text("{\"type\":\"ping\"}")])
    }

    func testTwoFramesInOneChunk() {
        var d = WSDecoder()
        XCTAssertEqual(d.feed(text("a") + text("b")), [.text("a"), .text("b")])
    }

    func testFragmentsWithInterleavedPing() {
        var d = WSDecoder()
        let a = WSEncoder.clientFrame(.text, Data("hel".utf8), fin: false)
        let p = WSEncoder.clientFrame(.ping, Data("x".utf8))
        let b = WSEncoder.clientFrame(.continuation, Data("lo ".utf8), fin: false)
        let c = WSEncoder.clientFrame(.continuation, Data("世界".utf8), fin: true)
        XCTAssertEqual(d.feed(a + p + b + c), [.ping(Data("x".utf8)), .text("hello 世界")])
    }

    func testUTF8SplitAcrossFragments() {
        var d = WSDecoder()
        let bytes = Array("你".utf8)   // 3 字节，拆在两个分片里
        let a = WSEncoder.clientFrame(.text, Data(bytes[0..<1]), fin: false)
        let b = WSEncoder.clientFrame(.continuation, Data(bytes[1...]), fin: true)
        XCTAssertEqual(d.feed(a + b), [.text("你")])
    }

    func testUnmaskedRejected() {
        var d = WSDecoder()
        let ev = d.feed(Data([0x81, 0x02, 0x68, 0x69]))
        XCTAssertEqual(ev, [.fail(code: 1002, reason: "client frame not masked")])
        XCTAssertTrue(d.failed)
        XCTAssertEqual(d.feed(text("x")), [])
    }

    func testTooLongSingleFrameRejectedEarly() {
        var d = WSDecoder()
        // 只给头部（声明 64 KiB + 1），不给负载，也应立即判超长
        let f = WSEncoder.clientFrame(.text, Data(repeating: 0x61, count: 65537))
        let ev = d.feed(f.prefix(14))
        XCTAssertEqual(ev.count, 1)
        if case .fail(let code, _) = ev[0] { XCTAssertEqual(code, 1009) } else { XCTFail() }
    }

    func testExactly64KiBAccepted() {
        var d = WSDecoder()
        let s = String(repeating: "a", count: 65536)
        XCTAssertEqual(d.feed(text(s)), [.text(s)])
    }

    func testFragmentsSumTooLong() {
        var d = WSDecoder()
        let a = WSEncoder.clientFrame(.text, Data(repeating: 0x61, count: 40000), fin: false)
        let b = WSEncoder.clientFrame(.continuation, Data(repeating: 0x62, count: 30000), fin: true)
        let ev = d.feed(a + b)
        XCTAssertEqual(ev.count, 1)
        if case .fail(let code, _) = ev[0] { XCTAssertEqual(code, 1009) } else { XCTFail() }
    }

    func testSixtyFourBitLength() {
        var d = WSDecoder(maxMessage: 1 << 20)
        let s = String(repeating: "z", count: 70000)
        XCTAssertEqual(d.feed(text(s)), [.text(s)])
    }

    func testControlFrames() {
        var d = WSDecoder()
        XCTAssertEqual(d.feed(WSEncoder.clientFrame(.pong, Data())), [.pong(Data())])
        var p = Data([0x0F, 0xA1]); p.append(Data("bye".utf8))   // 4001
        XCTAssertEqual(d.feed(WSEncoder.clientFrame(.close, p)), [.close(code: 4001, reason: "bye")])
        var d2 = WSDecoder()
        XCTAssertEqual(d2.feed(WSEncoder.clientFrame(.close, Data())), [.close(code: nil, reason: "")])
    }

    func testFragmentedControlRejected() {
        var d = WSDecoder()
        let ev = d.feed(WSEncoder.clientFrame(.ping, Data("x".utf8), fin: false))
        if case .fail(let code, _) = ev.first { XCTAssertEqual(code, 1002) } else { XCTFail() }
    }

    func testControlFrameTooLong() {
        var d = WSDecoder()
        let ev = d.feed(WSEncoder.clientFrame(.ping, Data(repeating: 1, count: 126)))
        if case .fail(let code, _) = ev.first { XCTAssertEqual(code, 1002) } else { XCTFail() }
    }

    func testContinuationWithoutStart() {
        var d = WSDecoder()
        let ev = d.feed(WSEncoder.clientFrame(.continuation, Data("x".utf8)))
        if case .fail(let code, _) = ev.first { XCTAssertEqual(code, 1002) } else { XCTFail() }
    }

    func testNewMessageInsideFragmented() {
        var d = WSDecoder()
        let ev = d.feed(WSEncoder.clientFrame(.text, Data("a".utf8), fin: false) + text("b"))
        if case .fail(let code, _) = ev.first { XCTAssertEqual(code, 1002) } else { XCTFail() }
    }

    func testBinaryRejected() {
        var d = WSDecoder()
        let ev = d.feed(WSEncoder.clientFrame(.binary, Data([1, 2])))
        if case .fail(let code, _) = ev.first { XCTAssertEqual(code, 1003) } else { XCTFail() }
    }

    func testInvalidUTF8() {
        var d = WSDecoder()
        let ev = d.feed(WSEncoder.clientFrame(.text, Data([0xff, 0xfe])))
        if case .fail(let code, _) = ev.first { XCTAssertEqual(code, 1007) } else { XCTFail() }
    }

    func testRSVBitsRejected() {
        var d = WSDecoder()
        var f = text("x"); f[0] |= 0x40
        let ev = d.feed(f)
        if case .fail(let code, _) = ev.first { XCTAssertEqual(code, 1002) } else { XCTFail() }
    }

    func testServerFrameEncoding() {
        XCTAssertEqual(Array(WSEncoder.text("hi")), [0x81, 0x02, 0x68, 0x69])
        let mid = WSEncoder.text(String(repeating: "a", count: 300))
        XCTAssertEqual(Array(mid.prefix(4)), [0x81, 126, 0x01, 0x2c])
        let big = WSEncoder.text(String(repeating: "a", count: 70000))
        XCTAssertEqual(Array(big.prefix(10)), [0x81, 127, 0, 0, 0, 0, 0, 0x01, 0x11, 0x70])
        XCTAssertEqual(Array(WSEncoder.close(code: 4003)), [0x88, 0x02, 0x0F, 0xA3])
    }
}
