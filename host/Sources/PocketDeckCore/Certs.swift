import Foundation
import Security
import SystemConfiguration

/// 本机网络信息（§1.1 本机名单、§9 SAN 与二维码地址）。
public enum NetInfo {
    /// (接口名, IPv4)，不含回环，按接口顺序。
    public static func ipv4Interfaces() -> [(String, String)] {
        var out = [(String, String)]()
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return out }
        defer { freeifaddrs(ifap) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            defer { p = cur.pointee.ifa_next }
            guard let sa = cur.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            let flags = Int32(cur.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: host)
                if ip.hasPrefix("169.254.") { continue }
                out.append((String(cString: cur.pointee.ifa_name), ip))
            }
        }
        return out
    }

    /// 全部本机 IPv4（含 127.0.0.1），去重排序。
    public static func allIPv4() -> [String] {
        Array(Set(ipv4Interfaces().map { $0.1 } + ["127.0.0.1"])).sorted()
    }

    /// en0 的 IPv4，没有时取第一个非回环 IPv4。
    public static func primaryIPv4() -> String? {
        let l = ipv4Interfaces()
        return l.first(where: { $0.0 == "en0" })?.1 ?? l.first?.1
    }

    public static func localHostName() -> String {
        (SCDynamicStoreCopyLocalHostName(nil) as String?) ?? ProcessInfo.processInfo.hostName.replacingOccurrences(of: ".local", with: "")
    }

    public static func computerName() -> String {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? "Mac"
    }

    /// §1.1 本机名单（小写）。
    public static func localNames() -> Set<String> {
        var s = Set(allIPv4())
        s.insert("localhost"); s.insert("127.0.0.1")
        s.insert(localHostName().lowercased() + ".local")
        return Set(s.map { $0.lowercased() })
    }

    public static func osVersionString() -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
    }
}

public struct TLSMaterial {
    public let identity: SecIdentity
    /// 握手时跟服务器证书一起发的中间/根证书（自生成证书时 = 根证书，App 按指纹认它）。
    public var chain: [SecCertificate] = []
    /// 根证书 DER 的 SHA-256（小写十六进制）。自备证书时为 nil，App 走系统信任。
    public var caFingerprint: String? = nil
    /// 二维码与配对链接用的主机名（自备证书时为第一个 DNS SAN，否则为局域网 IP）。
    public let publicHost: String?
    public let custom: Bool
}

public enum CertError: Error, CustomStringConvertible {
    case openssl(String), importFailed(OSStatus), noIdentity, unsupported
    public var description: String {
        switch self {
        case .openssl(let s): return "openssl: \(s)"
        case .importFailed(let st): return "SecPKCS12Import failed (\(st))"
        case .noIdentity: return "p12 has no identity"
        case .unsupported: return "kSecImportToMemoryOnly needs macOS 15"
        }
    }
}

/// §9 证书生成与加载。
public final class CertManager {
    public let dir: URL
    let openssl = "/usr/bin/openssl"

    /// 根证书有效期写死成 1970–2049，不看当时的钟（PD_NO_RTC）
    let wideCA: Bool
    /// 墙钟，单测替换它来模拟时间跳变
    var now: () -> Date = Date.init
    /// server.crt 的起止时间，每 2 秒要比一次，不反复读盘
    private var serverDates: (Date, Date)?

    public init(dir: URL, wideCA: Bool = false) { self.dir = dir; self.wideCA = wideCA }

    func path(_ name: String) -> String { dir.appendingPathComponent(name).path }

    @discardableResult
    func run(_ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: openssl)
        p.arguments = args
        p.currentDirectoryURL = dir
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let od = out.fileHandleForReading.readDataToEndOfFile()
        let ed = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            throw CertError.openssl("\(args.first ?? "") exit \(p.terminationStatus): \(String(decoding: ed, as: UTF8.self).prefix(400))")
        }
        return String(decoding: od, as: UTF8.self)
    }

    var fm: FileManager { .default }

    /// 确保根证书与服务器证书存在且有效；返回 true 表示本次重签了服务器证书。
    @discardableResult
    public func ensure() throws -> Bool {
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(dir.path, 0o700)
        if !fm.fileExists(atPath: path("ca.crt")) || !fm.fileExists(atPath: path("ca.key")) {
            try generateCA()
            try generateServer()
            return true
        }
        if needsServerRenewal() {
            try generateServer()
            return true
        }
        return false
    }

    func writeConf(_ name: String, _ content: String) throws -> String {
        let u = dir.appendingPathComponent(name)
        try writeFileAtomic(Data(content.utf8), to: u, mode: 0o600)
        return u.path
    }

    func generateCA() throws {
        let host = NetInfo.localHostName()
        let conf = try writeConf("ca.cnf", """
        [req]
        distinguished_name = dn
        prompt = no
        [dn]
        CN = PocketDeck Local CA (\(host))
        O = PocketDeck
        [v3_ca]
        basicConstraints = critical, CA:TRUE
        keyUsage = critical, keyCertSign, cRLSign
        subjectKeyIdentifier = hash
        \(Self.caSection)
        """)
        try run(["genrsa", "-out", path("ca.key"), "3072"])
        chmod(path("ca.key"), 0o600)
        if wideCA {
            // 根证书不能按错的钟签：钟一校准它就过期或还没生效，重签又会换指纹，配过的手机全部作废
            try run(["req", "-new", "-key", path("ca.key"), "-config", conf, "-out", path("ca.csr")])
            try sign(["-selfsign", "-keyfile", path("ca.key"), "-in", path("ca.csr"), "-extensions", "v3_ca", "-config", conf, "-out", path("ca.crt")],
                     from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: 2_524_607_999))   // 2049-12-31，UTCTime 的上限
            try? fm.removeItem(atPath: path("ca.csr"))
        } else {
            try run(["req", "-x509", "-new", "-key", path("ca.key"), "-sha256", "-days", "3650",
                     "-config", conf, "-extensions", "v3_ca", "-out", path("ca.crt")])
        }
        try? fm.removeItem(atPath: conf)
        log("tls: generated root CA")
    }

    /// `openssl ca` 要的配置。能明确写起止时间的只有它，`x509 -req` 只会从系统时钟起算。
    private static let caSection = """
        [ca]
        default_ca = local
        [local]
        database = .ca-work/index.txt
        serial = .ca-work/serial
        new_certs_dir = .ca-work
        default_md = sha256
        policy = any
        unique_subject = no
        email_in_dn = no
        [any]
        commonName = supplied
        organizationName = optional
        """

    /// 用 `openssl ca` 签一张起止时间写死的证书
    private func sign(_ args: [String], from: Date, to: Date) throws {
        let work = dir.appendingPathComponent(".ca-work")
        try? fm.removeItem(at: work)       // 上次签到一半崩了会留下
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }
        var sb = randomBytes(16); sb[0] = (sb[0] & 0x7f) | 0x10   // 正数、不以 0 开头
        try Data().write(to: work.appendingPathComponent("index.txt"))
        try Data((sb.map { String(format: "%02X", $0) }.joined() + "\n").utf8).write(to: work.appendingPathComponent("serial"))
        try run(["ca", "-batch", "-notext", "-startdate", Self.asn1Time(from), "-enddate", Self.asn1Time(to)] + args)
    }

    /// 2050 年起要用四位年份
    static func asn1Time(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = d.timeIntervalSince1970 < 2_524_608_000 ? "yyMMddHHmmss'Z'" : "yyyyMMddHHmmss'Z'"
        return f.string(from: d)
    }

    public func currentSANs() -> (ips: [String], dns: [String]) {
        (NetInfo.allIPv4(), ["localhost", NetInfo.localHostName() + ".local"])
    }

    func generateServer() throws {
        serverDates = nil
        let (ips, dns) = currentSANs()
        var alt = [String]()
        for (i, d) in dns.enumerated() { alt.append("DNS.\(i + 1) = \(d)") }
        for (i, ip) in ips.enumerated() { alt.append("IP.\(i + 1) = \(ip)") }
        let conf = try writeConf("server.cnf", """
        [req]
        distinguished_name = dn
        prompt = no
        [dn]
        CN = \(NetInfo.localHostName()).local
        O = PocketDeck
        [v3_srv]
        basicConstraints = critical, CA:FALSE
        keyUsage = critical, digitalSignature, keyEncipherment
        extendedKeyUsage = serverAuth
        subjectKeyIdentifier = hash
        authorityKeyIdentifier = keyid
        subjectAltName = @alt
        [alt]
        \(alt.joined(separator: "\n"))
        \(Self.caSection)
        """)
        try run(["genrsa", "-out", path("server.key"), "2048"])
        chmod(path("server.key"), 0o600)
        try run(["req", "-new", "-key", path("server.key"), "-config", conf, "-out", path("server.csr")])
        // 共 397 天，往前留 1 天：钟往回拨几小时不用重签
        let t = now()
        try sign(["-cert", path("ca.crt"), "-keyfile", path("ca.key"), "-in", path("server.csr"),
                  "-extensions", "v3_srv", "-config", conf, "-out", path("server.crt")],
                 from: max(t.addingTimeInterval(-86400), Date(timeIntervalSince1970: 0)), to: t.addingTimeInterval(396 * 86400))
        let pass = base64url(randomBytes(24))
        try writeFileAtomic(Data((pass + "\n").utf8), to: dir.appendingPathComponent("server.pass"), mode: 0o600)
        try run(["pkcs12", "-export", "-in", path("server.crt"), "-inkey", path("server.key"),
                 "-name", "PocketDeck", "-certpbe", "PBE-SHA1-3DES", "-keypbe", "PBE-SHA1-3DES",
                 "-passout", "file:" + path("server.pass"), "-out", path("server.p12")])
        chmod(path("server.p12"), 0o600)
        try? fm.removeItem(atPath: path("server.csr"))
        try? fm.removeItem(atPath: conf)
        log("tls: issued server certificate, SAN ip=\(ips.joined(separator: ",")) dns=\(dns.joined(separator: ","))")
    }

    func needsServerRenewal() -> Bool {
        for f in ["server.crt", "server.key", "server.p12", "server.pass"] where !fm.fileExists(atPath: path(f)) {
            log("tls: \(f) missing, reissuing"); return true
        }
        if !serverDatesOK() {
            log("tls: server certificate not valid now or expires within 30 days, reissuing"); return true
        }
        guard let text = try? run(["x509", "-in", path("server.crt"), "-noout", "-text"]) else { return true }
        let (ips, dns) = currentSANs()
        var have = Set<String>()
        for part in text.components(separatedBy: CharacterSet(charactersIn: ",\n")) {
            let t = part.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("IP Address:") { have.insert(String(t.dropFirst("IP Address:".count))) }
            if t.hasPrefix("DNS:") { have.insert(String(t.dropFirst(4))) }
        }
        let want = Set(ips + dns)
        if !want.isSubset(of: have) {
            log("tls: local addresses changed (missing \(want.subtracting(have).sorted().joined(separator: ","))), reissuing")
            return true
        }
        return false
    }

    /// 服务器证书按现在的钟是否有效，且剩余不少于 30 天
    func serverDatesOK() -> Bool {
        if serverDates == nil, #available(macOS 15.0, *), let d = der("server.crt"), let c = SecCertificateCreateWithData(nil, d as CFData),
           let nb = SecCertificateCopyNotValidBeforeDate(c) as Date?, let na = SecCertificateCopyNotValidAfterDate(c) as Date? {
            serverDates = (nb, na)
        }
        guard let (nb, na) = serverDates else { return false }
        let t = now()
        return t >= nb && t < na.addingTimeInterval(-30 * 86400)
    }

    // MARK: 加载

    public func loadIdentity() throws -> TLSMaterial {
        let customP12 = dir.appendingPathComponent("custom.p12")
        if fm.fileExists(atPath: customP12.path) {
            let passFile = dir.appendingPathComponent("custom.pass")
            let pass = (try? String(contentsOf: passFile, encoding: .utf8))?.trimmingCharacters(in: .newlines) ?? ""
            let (id, cert) = try importP12(customP12, pass: pass)
            let host = firstDNSSAN(cert)
            log("tls: using custom.p12" + (host != nil ? " (public host from SAN)" : ""))
            return TLSMaterial(identity: id, publicHost: host, custom: true)
        }
        try ensure()
        let pass = (try String(contentsOfFile: path("server.pass"), encoding: .utf8)).trimmingCharacters(in: .newlines)
        let (id, _) = try importP12(dir.appendingPathComponent("server.p12"), pass: pass)
        var m = TLSMaterial(identity: id, publicHost: nil, custom: false)
        if let der = caDER(), let ca = SecCertificateCreateWithData(nil, der as CFData) {
            m.chain = [ca]
            m.caFingerprint = sha256Hex(der)
        }
        return m
    }

    func importP12(_ url: URL, pass: String) throws -> (SecIdentity, SecCertificate?) {
        guard #available(macOS 15.0, *) else { throw CertError.unsupported }
        let data = try Data(contentsOf: url)
        var items: CFArray?
        let opts: [String: Any] = [kSecImportExportPassphrase as String: pass,
                                   kSecImportToMemoryOnly as String: kCFBooleanTrue as Any]
        let st = SecPKCS12Import(data as CFData, opts as CFDictionary, &items)
        guard st == errSecSuccess else { throw CertError.importFailed(st) }
        guard let arr = items as? [[String: Any]], let first = arr.first,
              let idAny = first[kSecImportItemIdentity as String] else { throw CertError.noIdentity }
        let identity = idAny as! SecIdentity
        var cert: SecCertificate?
        SecIdentityCopyCertificate(identity, &cert)
        return (identity, cert)
    }

    func firstDNSSAN(_ cert: SecCertificate?) -> String? {
        guard let cert,
              let vals = SecCertificateCopyValues(cert, [kSecOIDSubjectAltName] as CFArray, nil) as? [String: Any],
              let san = vals[kSecOIDSubjectAltName as String] as? [String: Any],
              let list = san[kSecPropertyKeyValue as String] as? [[String: Any]] else { return nil }
        for e in list {
            if (e[kSecPropertyKeyLabel as String] as? String) == "DNS Name", let v = e[kSecPropertyKeyValue as String] as? String {
                return v
            }
        }
        return nil
    }

    // MARK: 安装服务用

    public func caPEM() -> String? { try? String(contentsOfFile: path("ca.crt"), encoding: .utf8) }

    public func caDER() -> Data? { der("ca.crt") }

    func der(_ name: String) -> Data? {
        guard let pem = try? String(contentsOfFile: path(name), encoding: .utf8) else { return nil }
        let b64 = pem.components(separatedBy: "\n").filter { !$0.hasPrefix("-----") }.joined()
        return Data(base64Encoded: b64)
    }

    public func mobileconfig() -> Data? {
        guard let der = caDER() else { return nil }
        let host = NetInfo.localHostName()
        // UUID 由 CA 内容派生，重复下载得到同一个描述文件
        let h = sha256Hex(der.base64EncodedString())
        func uuid(_ off: Int) -> String {
            let s = Array(h.dropFirst(off).prefix(32))
            return String(s[0..<8]) + "-" + String(s[8..<12]) + "-" + String(s[12..<16]) + "-" + String(s[16..<20]) + "-" + String(s[20..<32])
        }
        let plist: [String: Any] = [
            "PayloadType": "Configuration",
            "PayloadVersion": 1,
            "PayloadIdentifier": "me.ariaki.pocketdeck.ca",
            "PayloadUUID": uuid(0).uppercased(),
            "PayloadDisplayName": "PocketDeck root certificate (\(host))",
            "PayloadDescription": "Lets this device trust PocketDeck on \(host).",
            "PayloadOrganization": "PocketDeck",
            "PayloadContent": [[
                "PayloadType": "com.apple.security.root",
                "PayloadVersion": 1,
                "PayloadIdentifier": "me.ariaki.pocketdeck.ca.root",
                "PayloadUUID": uuid(32).uppercased(),
                "PayloadDisplayName": "PocketDeck Local CA (\(host))",
                "PayloadCertificateFileName": "PocketDeck-CA.crt",
                "PayloadContent": der,
            ]],
        ]
        return try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }
}
