import XCTest
@testable import DeckCore

/// 本机壳：从控制口领凭据、只放内存、失效后重领。
@MainActor
final class LocalLinkTests: XCTestCase {
    final class Box { var ws: [FakeTransport] = []; var claims = 0; var next: LocalCredential? }

    private func rig(_ c: LocalCredential? = nil) -> (DeckStore, MemoryCredentialStore, FakeScheduler, Box, LocalLinker) {
        let creds = MemoryCredentialStore(), s = FakeScheduler(), box = Box()
        let deps = DeckDeps(creds: creds, scheduler: s, nowMs: { 1_000 + s.now * 1000 }, uptime: { s.now },
                            makeTransport: { t in let f = FakeTransport(t); box.ws.append(f); return f })
        let store = DeckStore(platform: "macos", credential: c, deps: deps)
        let link = LocalLinker(store: store, scheduler: s, now: { s.now }) { box.claims += 1; return box.next }
        return (store, creds, s, box, link)
    }
    private func cred(_ n: Int) -> LocalCredential {
        LocalCredential(host: "127.0.0.1:28610", fp: String(repeating: "ab", count: 32), deviceID: "d_\(n)", token: "t\(n)")
    }
    /// 让 LocalLinker 里的 Task 跑完
    private func settle() async { for _ in 0..<10 { await Task.yield() } }

    func testReplyParsing() {
        let ok = LocalCredential(reply: #"{"ok":true,"host":"127.0.0.1:28610","fp":null,"device_id":"d_a","token":"t"}"#)
        XCTAssertEqual(ok, LocalCredential(host: "127.0.0.1:28610", fp: nil, deviceID: "d_a", token: "t"))
        for bad in [#"{"ok":false,"error":"unknown_cmd"}"#, #"{"ok":true,"host":"127.0.0.1","device_id":"d","token":"t"}"#,
                    #"{"ok":true,"host":"127.0.0.1:1","token":"t"}"#, "", "x"] {
            XCTAssertNil(LocalCredential(reply: bad), bad)
        }
    }

    func testGivenCredentialConnects() throws {
        let (store, creds, _, box, _) = rig(cred(1))
        XCTAssertEqual(store.conn, .connecting)
        XCTAssertEqual(creds.value?.deviceID, "d_1")
        let ws = try XCTUnwrap(box.ws.last)
        XCTAssertEqual(ws.target, Session.Target(host: "127.0.0.1:28610", fp: String(repeating: "ab", count: 32)))
        ws.open()
        XCTAssertEqual(ws.sent[0]["token"] as? String, "t1")
        ws.recv(Rig.welcome)
        XCTAssertEqual(store.conn, .connected)
    }

    /// Host 没起来 → 每 2 秒试；起来 → 领到就连；连着时不再领；被撤销 → 重新领一份再连
    func testRetryThenReclaimAfterRevoke() async {
        let (store, _, s, box, link) = rig()
        link.start(); await settle()
        XCTAssertEqual(box.claims, 1); XCTAssertEqual(store.conn, .unpaired)
        s.advance(1.9); await settle(); XCTAssertEqual(box.claims, 1)
        s.advance(0.1); await settle(); XCTAssertEqual(box.claims, 2)
        box.next = cred(1)
        s.advance(2); await settle()
        XCTAssertEqual(box.claims, 3); XCTAssertEqual(store.conn, .connecting)
        s.advance(2); await settle(); XCTAssertEqual(box.claims, 3, "刚领完还在连，不重领")
        box.ws.last!.open(); box.ws.last!.recv(Rig.welcome)
        XCTAssertEqual(store.conn, .connected)
        box.next = cred(2)
        box.ws.last!.recv(["type": "error", "code": "revoked", "message": ""])
        s.advance(2); await settle()
        XCTAssertEqual(box.claims, 4)
        box.ws.last!.open()
        XCTAssertEqual(box.ws.last!.sent[0]["token"] as? String, "t2")
        link.stop()
    }

    /// Host 重启后一直连不上（比如数据目录换了、证书也换了）：过了宽限重领
    func testReclaimWhileReconnecting() async {
        let (store, _, s, box, link) = rig()
        box.next = cred(1)
        link.start(); await settle()
        box.ws.last!.drop(nil)
        guard case .reconnecting = store.conn else { return XCTFail("\(store.conn)") }
        box.next = cred(2)
        for _ in 0..<4 { s.advance(2); await settle() }
        XCTAssertEqual(box.claims, 2)
        box.ws.last!.open()
        XCTAssertEqual(box.ws.last!.sent[0]["token"] as? String, "t2")
        link.stop()
    }

    /// 壳发给 Host 的命令（指针排除、请求授权）原样到控制口
    func testSendReachesSocket() async throws {
        let path = "/tmp/pd-send-\(getpid()).sock"
        unlink(path); defer { unlink(path) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0); defer { close(fd) }
        var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        XCTAssertEqual(withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }, 0)
        listen(fd, 1)
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        LocalControl.send(["cmd": "pointer.exclude", "display": "UU"], socket: path)
        let got = await Task.detached { () -> String in
            let c = accept(fd, nil, nil); guard c >= 0 else { return "" }
            defer { close(c) }
            var b = [UInt8](repeating: 0, count: 512); let n = read(c, &b, 512)
            return String(decoding: b[0..<max(n, 0)], as: UTF8.self)
        }.value
        let o = try XCTUnwrap(WireCodec.decode(got.trimmingCharacters(in: .newlines)))
        XCTAssertEqual(o["cmd"] as? String, "pointer.exclude"); XCTAssertEqual(o["display"] as? String, "UU")
    }

    func testSocketMissing() {
        XCTAssertNil(ControlSocket.request(path: "/tmp/pd-no-such.sock", line: "{}"))
        XCTAssertNil(ControlSocket.request(path: "/" + String(repeating: "x", count: 200), line: "{}"))
    }
}
