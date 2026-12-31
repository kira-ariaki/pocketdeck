// 配对链接（protocol.md §4）：pocketdeck://pair?h=<ip:port>&c=<26 位配对码>&fp=<64 位小写 hex>
// 不合法返回 nil。fp 缺省表示 Host 用自备证书，按系统信任校验。
import Foundation

public struct PairLink: Equatable, Sendable {
    /// "<主机>:<端口>"
    public let host: String
    /// 配对码，base32 小写 26 字符
    public let code: String
    /// Host 根证书 DER 的 SHA-256，小写 hex；nil = 自备证书
    public let fp: String?

    public init?(string: String) {
        guard let u = URL(string: string) else { return nil }
        self.init(url: u)
    }

    public init?(url: URL) {
        guard url.scheme?.lowercased() == "pocketdeck", url.host?.lowercased() == "pair",
              url.path.isEmpty || url.path == "/",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = comps.queryItems else { return nil }
        var seen: [String: String] = [:]
        for it in items {
            guard seen[it.name] == nil, let v = it.value else { return nil }   // 重复或无值
            seen[it.name] = v
        }
        guard let h = seen["h"], Self.validHostPort(h),
              let c0 = seen["c"] else { return nil }
        let c = c0.lowercased()
        guard c.count == 26, c.allSatisfy({ ("a"..."z").contains($0) || ("2"..."7").contains($0) }) else { return nil }
        var fp: String? = nil
        if let f0 = seen["fp"] {
            let f = f0.lowercased()
            guard f.count == 64, f.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return nil }
            fp = f
        }
        self.host = h; self.code = c; self.fp = fp
    }

    /// "host:port"：主机名只许字母数字 . -，端口 1–65535。不接受 IPv6 字面量、用户信息、路径。
    static func validHostPort(_ s: String) -> Bool {
        guard let i = s.lastIndex(of: ":") else { return false }
        let name = s[..<i], port = s[s.index(after: i)...]
        guard !name.isEmpty, name.count <= 253,
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }),
              !name.hasPrefix("."), !name.hasPrefix("-"),
              !port.isEmpty, port.count <= 5, port.allSatisfy({ $0.isASCII && $0.isNumber }),
              let p = Int(port), (1...65535).contains(p) else { return false }
        return true
    }

    /// 主机部分（去掉端口），给 SSL 策略按名字/IP 校验用
    var hostName: String { Self.hostName(of: host) }
    static func hostName(of hostPort: String) -> String {
        guard let i = hostPort.lastIndex(of: ":") else { return hostPort }
        return String(hostPort[..<i])
    }
}
