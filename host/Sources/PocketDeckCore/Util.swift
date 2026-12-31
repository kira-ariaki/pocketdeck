import Foundation
import CryptoKit
import Security

public func nowMs() -> Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded()) }
public func monoSec() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

public func randomBytes(_ n: Int) -> [UInt8] {
    var b = [UInt8](repeating: 0, count: n)
    let rc = SecRandomCopyBytes(kSecRandomDefault, n, &b)
    precondition(rc == errSecSuccess, "SecRandomCopyBytes failed")
    return b
}

/// RFC 4648 base32，小写，无填充。
public func base32Lower(_ bytes: [UInt8]) -> String {
    let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")
    var out = ""
    var buffer = 0, bits = 0
    for b in bytes {
        buffer = (buffer << 8) | Int(b); bits += 8
        while bits >= 5 {
            out.append(alphabet[(buffer >> (bits - 5)) & 31]); bits -= 5
        }
    }
    if bits > 0 { out.append(alphabet[(buffer << (5 - bits)) & 31]) }
    return out
}

public func base64url(_ bytes: [UInt8]) -> String {
    Data(bytes).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

public func sha256Hex(_ d: Data) -> String {
    SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
}

public func sha256Hex(_ s: String) -> String {
    SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
}

/// 常量时间比较：长度不同也走完整个循环。
public func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    let n = max(a.count, b.count)
    var diff = UInt8(a.count == b.count ? 0 : 1)
    for i in 0..<n {
        let x = i < a.count ? a[i] : 0
        let y = i < b.count ? b[i] : 0
        diff |= x ^ y
    }
    return diff == 0
}

public func randomAlnum(_ n: Int) -> String {
    let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
    var out = ""
    while out.count < n {
        for b in randomBytes(n * 2) where b < 252 {   // 252 = 36*7，避免取模偏差
            out.append(alphabet[Int(b) % 36])
            if out.count == n { break }
        }
    }
    return out
}

// MARK: JSON

public typealias JSONObject = [String: Any]

public func jsonString(_ obj: Any) -> String {
    guard JSONSerialization.isValidJSONObject(obj),
          let d = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes, .sortedKeys]) else {
        return "{}"
    }
    return String(decoding: d, as: UTF8.self)
}

public func parseJSONObject(_ s: String) -> JSONObject? {
    guard let d = s.data(using: .utf8),
          let o = try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) as? JSONObject else { return nil }
    return o
}

/// JSONSerialization 把 true/false 也解成 NSNumber；这里严格区分布尔与数字。
public func jsonBool(_ v: Any?) -> Bool? {
    guard let n = v as? NSNumber else { return nil }
    return CFGetTypeID(n) == CFBooleanGetTypeID() ? n.boolValue : nil
}

public func jsonNumber(_ v: Any?) -> Double? {
    guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
    let d = n.doubleValue
    return d.isFinite ? d : nil
}

public func jsonInt(_ v: Any?) -> Int? {
    guard let d = jsonNumber(v), d == d.rounded(), abs(d) < 9.0e15 else { return nil }
    return Int(d)
}

// MARK: Files

public func writeFileAtomic(_ data: Data, to url: URL, mode: Int16 = 0o600) throws {
    let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).tmp\(getpid())")
    FileManager.default.createFile(atPath: tmp.path, contents: nil, attributes: [.posixPermissions: mode])
    let h = try FileHandle(forWritingTo: tmp)
    try h.write(contentsOf: data)
    try h.close()
    chmod(tmp.path, mode_t(mode))
    if rename(tmp.path, url.path) != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
}

// MARK: Log

public final class Log {
    public static let shared = Log()
    private var handle: FileHandle?
    private let lock = NSLock()
    private let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    public func open(at url: URL) {
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        handle = try? FileHandle(forWritingTo: url)
        _ = try? handle?.seekToEnd()
    }

    /// 令牌、配对码、令牌哈希一律不许传进来。
    public func write(_ msg: String) {
        lock.lock(); defer { lock.unlock() }
        let line = "\(fmt.string(from: Date())) \(msg)\n"
        FileHandle.standardOutput.write(Data(line.utf8))
        if let h = handle { try? h.write(contentsOf: Data(line.utf8)) }
    }
}

public func log(_ msg: String) { Log.shared.write(msg) }
