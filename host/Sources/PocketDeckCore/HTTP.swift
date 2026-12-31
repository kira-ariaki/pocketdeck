import Foundation

public struct HTTPRequest {
    public var method: String
    public var target: String
    public var version: String
    public var headers: [String: String]   // 小写键

    public var path: String {
        let t = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "/"
        return t.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? "/"
    }

    public func header(_ k: String) -> String? { headers[k.lowercased()] }

    public var isWebSocketUpgrade: Bool {
        (header("upgrade")?.lowercased() == "websocket") &&
        (header("connection")?.lowercased().split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == "upgrade" } ?? false)
    }

    /// 返回 (请求, 头部占用字节数)；数据不全返回 nil；格式错抛出。
    public static func parse(_ buf: Data) throws -> (HTTPRequest, Int)? {
        guard let r = buf.range(of: Data("\r\n\r\n".utf8)) else {
            if buf.count > 16 * 1024 { throw HTTPError.tooLarge }
            return nil
        }
        let head = String(decoding: buf[buf.startIndex..<r.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { throw HTTPError.bad }
        let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard first.count == 3, first[2].hasPrefix("HTTP/1.") else { throw HTTPError.bad }
        var h = [String: String]()
        for l in lines {
            guard let c = l.firstIndex(of: ":") else { throw HTTPError.bad }
            let k = l[..<c].trimmingCharacters(in: .whitespaces).lowercased()
            let v = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
            if let old = h[k] { h[k] = old + ", " + v } else { h[k] = v }
        }
        return (HTTPRequest(method: String(first[0]), target: String(first[1]), version: String(first[2]), headers: h),
                r.upperBound - buf.startIndex)
    }
}

public enum HTTPError: Error { case bad, tooLarge }

public enum HTTP {
    public static let securityHeaders: [(String, String)] = [
        ("Content-Security-Policy", "default-src 'self'; connect-src 'self' wss:; img-src 'self' data:; style-src 'self'; script-src 'self'; base-uri 'none'; frame-ancestors 'none'"),
        ("X-Content-Type-Options", "nosniff"),
        ("Referrer-Policy", "no-referrer"),
        ("Cache-Control", "no-store"),
    ]

    static let reasons: [Int: String] = [200: "OK", 101: "Switching Protocols", 400: "Bad Request", 403: "Forbidden",
                                         404: "Not Found", 405: "Method Not Allowed", 426: "Upgrade Required",
                                         500: "Internal Server Error"]

    public static func response(_ status: Int, contentType: String = "text/plain; charset=utf-8", body: Data,
                                extra: [(String, String)] = [], headOnly: Bool = false,
                                secure: Bool = true) -> Data {
        var s = "HTTP/1.1 \(status) \(reasons[status] ?? "Status")\r\n"
        s += "Content-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        if secure { for (k, v) in securityHeaders { s += "\(k): \(v)\r\n" } }
        for (k, v) in extra { s += "\(k): \(v)\r\n" }
        s += "\r\n"
        var d = Data(s.utf8)
        if !headOnly { d.append(body) }
        return d
    }

    public static func text(_ status: Int, _ msg: String, secure: Bool = true) -> Data {
        response(status, body: Data(msg.utf8), secure: secure)
    }

    /// The page at "/". The CSP allows no inline style or script, so plain HTML only.
    public static let landingPage = """
    <!doctype html>
    <html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
    <title>PocketDeck</title></head>
    <body><main>
    <h1>PocketDeck is running on this Mac</h1>
    <p>This page does nothing else.</p>
    </main></body></html>
    """
}
