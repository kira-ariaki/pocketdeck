import XCTest
import Security
@testable import PocketDeckCore

/// 没有 RTC 的机器：证书在错的时间签出来，钟校准之后还要能用。
final class ClockJumpTests: XCTestCase {
    var dir: URL!
    let day = 86400.0
    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: "/tmp/pd-clock-\(getpid())")     // 控制口路径有长度上限，不用系统临时目录
        try? FileManager.default.removeItem(at: dir)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    /// 客户端的校验（同 DeckCore Pinning.evaluate：只认这张根，按 SSL 策略核对主机名），时间可以指定
    static func trusted(_ chain: [SecCertificate], ca: SecCertificate, at: Date?) -> Bool {
        var t: SecTrust?
        guard SecTrustCreateWithCertificates(chain as CFArray, SecPolicyCreateSSL(true, "127.0.0.1" as CFString), &t) == errSecSuccess, let t else { return false }
        SecTrustSetAnchorCertificates(t, [ca] as CFArray)
        SecTrustSetAnchorCertificatesOnly(t, true)
        if let at { SecTrustSetVerifyDate(t, at as CFDate) }
        var err: CFError?
        let ok = SecTrustEvaluateWithError(t, &err)
        if !ok { print("CLOCK 拒绝：\(err.map { CFErrorCopyDescription($0) as String } ?? "")") }
        return ok
    }
    private func cert(_ m: CertManager, _ n: String) throws -> SecCertificate {
        try XCTUnwrap(SecCertificateCreateWithData(nil, try XCTUnwrap(m.der(n)) as CFData))
    }

    func testCertificatesAcrossJumps() throws {
        let real = Date()
        // 首次启动时的钟：1970 年、差 3 年、差几天（两个方向）、快 5 年
        for start in [Date(timeIntervalSince1970: 100), real - 1100 * day, real - 5 * day, real + 5 * day, real + 1800 * day] {
            try? FileManager.default.removeItem(at: dir)
            let m = CertManager(dir: dir, wideCA: true)
            m.now = { start }
            XCTAssertTrue(try m.ensure())
            let ca = try cert(m, "ca.crt")
            XCTAssertTrue(Self.trusted([try cert(m, "server.crt"), ca], ca: ca, at: start), "签的时候就要能用：\(start)")
            m.now = { real }
            if !m.serverDatesOK() { XCTAssertTrue(try m.ensure(), "\(start)") }
            XCTAssertEqual(try cert(m, "ca.crt"), ca, "根证书不变，配过的设备不作废")
            XCTAssertTrue(Self.trusted([try cert(m, "server.crt"), ca], ca: ca, at: real), "校准之后：\(start)")
            XCTAssertFalse(try m.ensure(), "不反复重签")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(".ca-work").path))
    }

    /// 默认（有 RTC 的 Mac）还是 10 年
    func testDefaultCAIsTenYears() throws {
        for (wide, days) in [(false, 3650.0), (true, 29219.0)] {
            try? FileManager.default.removeItem(at: dir)
            let m = CertManager(dir: dir, wideCA: wide)
            try m.ensure()
            let ca = try cert(m, "ca.crt")
            guard #available(macOS 15.0, *) else { return }
            let a = try XCTUnwrap(SecCertificateCopyNotValidBeforeDate(ca) as Date?), b = try XCTUnwrap(SecCertificateCopyNotValidAfterDate(ca) as Date?)
            XCTAssertEqual(b.timeIntervalSince(a) / day, days, accuracy: 2)
        }
    }

    // MARK: 真的 Host

    private final class Client: NSObject, URLSessionDelegate {
        var fp = "", at: Date?
        func urlSession(_ s: URLSession, didReceive c: URLAuthenticationChallenge,
                        completionHandler done: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            guard let t = c.protectionSpace.serverTrust, let chain = SecTrustCopyCertificateChain(t) as? [SecCertificate],
                  let ca = chain.first(where: { sha256Hex(SecCertificateCopyData($0) as Data) == fp }),
                  ClockJumpTests.trusted(chain, ca: ca, at: at) else { return done(.cancelAuthenticationChallenge, nil) }
            done(.useCredential, URLCredential(trust: t))
        }
    }
    /// 按系统现在的（对的）时间校验证书连一次
    private func connects(_ fp: String, port: Int) -> Bool {
        let c = Client(); c.fp = fp
        let s = URLSession(configuration: .ephemeral, delegate: c, delegateQueue: nil)
        defer { s.invalidateAndCancel() }
        let e = expectation(description: "https"); var ok = false
        s.dataTask(with: URL(string: "https://127.0.0.1:\(port)/")!) { _, r, _ in
            ok = (r as? HTTPURLResponse)?.statusCode == 200; e.fulfill()
        }.resume()
        wait(for: [e], timeout: 10)
        return ok
    }

    /// Host 在错的时间起来，运行中钟被校准：不重启、不换根证书、旧凭据还认
    func testRunningHostRecovers() throws {
        let h = PDHost(config: .fromEnvironment(["PD_DATA_DIR": dir.path, "PD_PORT": "28640", "PD_CERT_PORT": "28639", "PD_INJECTOR": "record",
                                                 "PD_LAN": "0", "PD_NO_UI": "1", "PD_NO_RTC": "1"]))
        h.certs.now = { Date() - 1100 * 86400 }
        try pdQueue.sync { try h.start() }
        defer {
            pdQueue.sync { h.timers.forEach { $0.cancel() }; h.mainServer?.stopListening(); h.control?.stop() }
        }
        let cred = pdQueue.sync { h.pairLocal(name: "壳") }
        let fp = try XCTUnwrap(cred["fp"] as? String)
        Thread.sleep(forTimeInterval: 0.5)
        // 壳在钟还错的时候就连着
        let c = Client(); c.fp = fp; c.at = h.certs.now()
        let session = URLSession(configuration: .ephemeral, delegate: c, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let ws = session.webSocketTask(with: URL(string: "wss://127.0.0.1:28640/ws")!)
        ws.resume()
        func send(_ o: JSONObject) { ws.send(.string(jsonString(o))) { _ in } }
        func receive(_ type: String) -> Bool {
            for _ in 0..<30 {
                let e = expectation(description: type); var got: String?
                ws.receive { r in if case .success(.string(let s))? = Optional(r) { got = parseJSONObject(s)?["type"] as? String }; e.fulfill() }
                guard XCTWaiter().wait(for: [e], timeout: 5) == .completed, let got else { return false }
                if got == type { return true }
            }
            return false
        }
        send(["type": "hello", "proto": 1, "device_id": cred["device_id"]!, "token": cred["token"]!])
        XCTAssertTrue(receive("welcome"))
        XCTAssertFalse(connects(fp, port: 28640), "证书三年前就过期，对的钟应当拒绝")
        pdQueue.sync { h.certs.now = Date.init }
        var ok = false                                          // 由 Host 自己每 2 秒的检查发现
        for _ in 0..<20 where !ok { Thread.sleep(forTimeInterval: 1); send(["type": "ping", "ts": 1]); ok = connects(fp, port: 28640) }
        XCTAssertTrue(ok)
        XCTAssertTrue(receive("pong"))
        send(["type": "sys.subscribe", "on": true])
        XCTAssertTrue(receive("sys"), "重签之后旧连接还在")
        pdQueue.sync {
            XCTAssertEqual(h.tls?.caFingerprint, fp)
            XCTAssertNotNil(h.devices.verify(deviceId: cred["device_id"] as? String, token: cred["token"] as! String))
        }
        let mode = try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o700)
    }

    /// 端口被占时 Host 不死等：占用者走了就自己接上
    func testListenerRetries() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_port = UInt16(28641).bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
        XCTAssertEqual(withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }, 0)
        listen(fd, 1)
        let w = WebServer(name: "retry", port: 28641, identity: nil)
        try pdQueue.sync { try w.listen(host: "127.0.0.1") }
        defer { pdQueue.sync { w.stopListening() } }
        Thread.sleep(forTimeInterval: 1)
        func ready() -> Bool { pdQueue.sync { if case .ready? = w.listener?.state { return true }; return false } }
        XCTAssertFalse(ready(), "端口还占着")
        close(fd)
        var ok = false
        for _ in 0..<20 where !ok { Thread.sleep(forTimeInterval: 0.5); ok = ready() }
        XCTAssertTrue(ok)
    }

    func testStatusAndAskInRecordMode() throws {
        let h = PDHost(config: .fromEnvironment(["PD_DATA_DIR": dir.path, "PD_INJECTOR": "record"]))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        h.devices = DeviceStore(url: h.config.devicesFile)
        h.injectorMode = "record"
        XCTAssertEqual(h.handleControl(["cmd": "status"])["local_connected"] as? Bool, false)
        XCTAssertEqual(h.handleControl(["cmd": "ax.request"])["asked"] as? Bool, false, "record 模式不弹授权")
    }
}
