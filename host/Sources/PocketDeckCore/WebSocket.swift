import Foundation

/// RFC 6455 帧编解码。服务端视角：客户端帧必须带掩码；单条消息（含分片合并后）上限 64 KiB。
public enum WSEvent: Equatable {
    case text(String)
    case ping(Data)
    case pong(Data)
    case close(code: UInt16?, reason: String)
    /// 协议违规，应以该关闭码关闭连接。
    case fail(code: UInt16, reason: String)
}

public enum WSOpcode: UInt8 {
    case continuation = 0x0, text = 0x1, binary = 0x2, close = 0x8, ping = 0x9, pong = 0xA
}

public struct WSDecoder {
    public let maxMessage: Int
    private var buf = [UInt8]()
    private var fragOpcode: UInt8? = nil
    private var fragData = [UInt8]()
    public private(set) var failed = false

    public init(maxMessage: Int = 64 * 1024) { self.maxMessage = maxMessage }

    /// 喂入数据，返回解出的事件。一旦出现 `.fail` 后续不再解析。
    public mutating func feed(_ data: Data) -> [WSEvent] {
        guard !failed else { return [] }
        buf.append(contentsOf: data)
        var out = [WSEvent]()
        while !failed {
            guard let ev = next() else { break }
            if let e = ev { out.append(e) }
        }
        return out
    }

    private mutating func fail(_ code: UInt16, _ reason: String) -> WSEvent? {
        failed = true; buf.removeAll()
        return .fail(code: code, reason: reason)
    }

    /// nil = 数据不够；.some(nil) = 消费了一帧但没产生事件（中间分片）。
    private mutating func next() -> WSEvent?? {
        guard buf.count >= 2 else { return nil }
        let b0 = buf[0], b1 = buf[1]
        let fin = b0 & 0x80 != 0
        if b0 & 0x70 != 0 { return .some(fail(1002, "rsv bits set")) }
        let op = b0 & 0x0F
        let masked = b1 & 0x80 != 0
        if !masked { return .some(fail(1002, "client frame not masked")) }
        var len = UInt64(b1 & 0x7F)
        var idx = 2
        if len == 126 {
            guard buf.count >= 4 else { return nil }
            len = UInt64(buf[2]) << 8 | UInt64(buf[3]); idx = 4
        } else if len == 127 {
            guard buf.count >= 10 else { return nil }
            len = 0
            for i in 2..<10 { len = len << 8 | UInt64(buf[i]) }
            if len >> 63 != 0 { return .some(fail(1002, "bad length")) }
            idx = 10
        }
        let isControl = op & 0x8 != 0
        if isControl {
            if !fin { return .some(fail(1002, "fragmented control frame")) }
            if len > 125 { return .some(fail(1002, "control frame too long")) }
        } else {
            // 尽早拒绝：不等整帧到齐就按声明长度判超长
            if len > UInt64(maxMessage) || UInt64(fragData.count) + len > UInt64(maxMessage) {
                return .some(fail(1009, "message too big"))
            }
        }
        guard buf.count >= idx + 4 else { return nil }
        let mask = Array(buf[idx..<(idx + 4)]); idx += 4
        let n = Int(len)
        guard buf.count >= idx + n else { return nil }
        var payload = Array(buf[idx..<(idx + n)])
        for i in 0..<payload.count { payload[i] ^= mask[i & 3] }
        buf.removeFirst(idx + n)

        switch op {
        case WSOpcode.ping.rawValue: return .some(.ping(Data(payload)))
        case WSOpcode.pong.rawValue: return .some(.pong(Data(payload)))
        case WSOpcode.close.rawValue:
            if payload.count == 1 { return .some(fail(1002, "bad close payload")) }
            if payload.count >= 2 {
                let code = UInt16(payload[0]) << 8 | UInt16(payload[1])
                guard let reason = String(validatingUTF8Bytes: payload[2...]) else { return .some(fail(1007, "bad close reason")) }
                return .some(.close(code: code, reason: reason))
            }
            return .some(.close(code: nil, reason: ""))
        case WSOpcode.text.rawValue, WSOpcode.binary.rawValue:
            if fragOpcode != nil { return .some(fail(1002, "new message inside fragmented message")) }
            if fin { return .some(deliver(op, payload)) }
            fragOpcode = op; fragData = payload
            return .some(nil)
        case WSOpcode.continuation.rawValue:
            guard let fop = fragOpcode else { return .some(fail(1002, "continuation without start")) }
            fragData.append(contentsOf: payload)
            if fin {
                let all = fragData
                fragOpcode = nil; fragData = []
                return .some(deliver(fop, all))
            }
            return .some(nil)
        default:
            return .some(fail(1002, "unknown opcode"))
        }
    }

    private mutating func deliver(_ op: UInt8, _ payload: [UInt8]) -> WSEvent? {
        if op == WSOpcode.binary.rawValue { return fail(1003, "binary frames not supported") }
        guard let s = String(validatingUTF8Bytes: payload[...]) else { return fail(1007, "invalid utf-8") }
        return .text(s)
    }
}

extension String {
    init?(validatingUTF8Bytes bytes: ArraySlice<UInt8>) {
        var it = bytes.makeIterator()
        var dec = UTF8()
        var s = ""
        loop: while true {
            switch dec.decode(&it) {
            case .scalarValue(let u): s.unicodeScalars.append(u)
            case .emptyInput: break loop
            case .error: return nil
            }
        }
        self = s
    }
}

public enum WSEncoder {
    /// 服务端帧不加掩码。
    public static func frame(_ op: WSOpcode, _ payload: Data, fin: Bool = true) -> Data {
        var f = Data([UInt8(fin ? 0x80 : 0) | op.rawValue])
        let n = payload.count
        if n < 126 {
            f.append(UInt8(n))
        } else if n <= 0xFFFF {
            f.append(126); f.append(UInt8(n >> 8)); f.append(UInt8(n & 0xFF))
        } else {
            f.append(127)
            for i in (0..<8).reversed() { f.append(UInt8((n >> (8 * i)) & 0xFF)) }
        }
        f.append(payload)
        return f
    }

    public static func text(_ s: String) -> Data { frame(.text, Data(s.utf8)) }

    public static func close(code: UInt16, reason: String = "") -> Data {
        var p = Data([UInt8(code >> 8), UInt8(code & 0xFF)])
        p.append(Data(reason.utf8.prefix(123)))
        return frame(.close, p)
    }

    /// 测试用：按客户端方式加掩码编码。
    public static func clientFrame(_ op: WSOpcode, _ payload: Data, fin: Bool = true, mask: [UInt8] = [1, 2, 3, 4]) -> Data {
        var f = Data([UInt8(fin ? 0x80 : 0) | op.rawValue])
        let n = payload.count
        if n < 126 { f.append(0x80 | UInt8(n)) }
        else if n <= 0xFFFF { f.append(0x80 | 126); f.append(UInt8(n >> 8)); f.append(UInt8(n & 0xFF)) }
        else { f.append(0x80 | 127); for i in (0..<8).reversed() { f.append(UInt8((n >> (8 * i)) & 0xFF)) } }
        f.append(contentsOf: mask)
        f.append(contentsOf: payload.enumerated().map { $0.element ^ mask[$0.offset & 3] })
        return f
    }
}
