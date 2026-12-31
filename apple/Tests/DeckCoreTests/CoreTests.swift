import XCTest
import Security
@testable import DeckCore

// MARK: - 假依赖

@MainActor
final class FakeScheduler: Scheduler {
    var now = 0.0
    private var q: [(due: Double, seq: Int, c: Cancellable, f: @MainActor () -> Void)] = []
    private var n = 0
    func after(_ seconds: Double, _ f: @escaping @MainActor () -> Void) -> Cancellable {
        let c = Cancellable(); n += 1
        q.append((now + seconds, n, c, f))
        return c
    }
    var pendingDelays: [Double] { q.filter { !$0.c.isCancelled }.map { $0.due - now } }
    func advance(_ s: Double) {
        let end = now + s
        while true {
            q.removeAll { $0.c.isCancelled }
            guard let i = q.indices.filter({ q[$0].due <= end }).min(by: { (q[$0].due, q[$0].seq) < (q[$1].due, q[$1].seq) }) else { break }
            let e = q.remove(at: i)
            now = max(now, e.due)
            e.f()
        }
        now = end
    }
}

@MainActor
final class FakeTransport: WSTransport {
    var onOpen: (() -> Void)?
    var onText: ((String) -> Void)?
    var onData: ((Data) -> Void)?
    var onClose: ((Int?) -> Void)?
    let target: Session.Target
    var sent: [[String: Any]] = []
    var connected = false, closedByClient = false
    init(_ t: Session.Target) { target = t }
    func connect() { connected = true }
    func send(_ text: String) { sent.append(WireCodec.decode(text)!) }
    func close() { closedByClient = true }
    // 服务器侧
    func open() { onOpen?() }
    func recv(_ o: [String: Any]) { onText?(WireCodec.encode(o)!) }
    func recvData(_ d: Data) { onData?(d) }
    func drop(_ code: Int? = nil) { let c = onClose; c?(code) }
    var types: [String] { sent.compactMap { $0["type"] as? String } }
}

@MainActor
final class Rig {
    let sched = FakeScheduler()
    let creds: MemoryCredentialStore
    var wall = 1_734_160_000_000.0
    var transports: [FakeTransport] = []
    var ws: FakeTransport { transports.last! }
    let store: DeckStore
    var impl: DeckStoreImpl { store.impl! }

    init(creds: Credentials? = nil, platform: String = "ios") {
        let c = MemoryCredentialStore(creds)
        self.creds = c
        var me: Rig?
        let s = sched
        DeckDeps.testOverride = {
            DeckDeps(creds: c, scheduler: s, nowMs: { me!.wall }, uptime: { s.now },
                     makeTransport: { t in let f = FakeTransport(t); me!.transports.append(f); return f })
        }
        store = DeckStore(platform: platform)
        DeckDeps.testOverride = nil
        me = self
    }

    static let link = URL(string: "pocketdeck://pair?h=192.0.2.10:48470&c=abcdefghijklmnopqrstuvwxyz&fp=" + String(repeating: "ab", count: 32))!
    static let welcome: [String: Any] = ["type": "welcome", "device_id": "d_1", "scopes": ["input"],
                                         "host": ["name": "我的 Mac", "os": "macOS 27", "version": "0.2.0", "ax": true, "lan": true],
                                         "lease": ["held": false, "by_other": false]]

    /// 走完配对：扫码 → hello → pending → ok → welcome → snapshot
    func pairAndWelcome(rev: Int = 7) {
        store.handle(url: Rig.link)
        ws.open()
        ws.recv(["type": "pair.pending"])
        ws.recv(["type": "pair.ok", "device_id": "d_1", "token": "tok", "scopes": ["input"]])
        ws.recv(Rig.welcome)
        ws.recv(["type": "panel.snapshot", "rev": rev, "context": ["bundle_id": "com.apple.Terminal", "name": "终端"],
                 "strip": [], "deck": ["id": "terminal", "title": "终端", "cols": 3, "rows": 3, "items": []],
                 "apps": ["favorites": [], "running": []]])
    }
    func inputs(_ type: String) -> [[String: Any]] { ws.sent.filter { $0["type"] as? String == type } }
}

// MARK: - PairLink

final class PairLinkTests: XCTestCase {
    let fp = String(repeating: "0f", count: 32)
    func testValid() {
        let l = PairLink(string: "pocketdeck://pair?h=192.0.2.10:8470&c=abcdefghijklmnopqrstuvwx27&fp=\(fp)")
        XCTAssertEqual(l?.host, "192.0.2.10:8470")
        XCTAssertEqual(l?.code, "abcdefghijklmnopqrstuvwx27")
        XCTAssertEqual(l?.fp, fp)
        XCTAssertEqual(l?.hostName, "192.0.2.10")
    }
    func testNoFpAndUppercase() {
        let l = PairLink(string: "pocketdeck://pair?c=ABCDEFGHIJKLMNOPQRSTUVWXYZ&h=mac.example.com:443")
        XCTAssertEqual(l?.code, "abcdefghijklmnopqrstuvwxyz")
        XCTAssertNil(l?.fp)
        XCTAssertEqual(PairLink(string: "pocketdeck://pair?h=1.2.3.4:1&c=abcdefghijklmnopqrstuvwxyz&fp=\(fp.uppercased())")?.fp, fp)
    }
    func testInvalid() {
        let c = "abcdefghijklmnopqrstuvwxyz"
        let bad = [
            "https://pair?h=1.2.3.4:8470&c=\(c)",                       // scheme
            "pocketdeck://pairx?h=1.2.3.4:8470&c=\(c)",                 // host
            "pocketdeck://pair/x?h=1.2.3.4:8470&c=\(c)",                // path
            "pocketdeck://pair?c=\(c)",                                 // 缺 h
            "pocketdeck://pair?h=1.2.3.4:8470",                         // 缺 c
            "pocketdeck://pair?h=1.2.3.4&c=\(c)",                       // 缺端口
            "pocketdeck://pair?h=1.2.3.4:0&c=\(c)",                     // 端口 0
            "pocketdeck://pair?h=1.2.3.4:70000&c=\(c)",                 // 端口越界
            "pocketdeck://pair?h=[::1]:8470&c=\(c)",                    // IPv6
            "pocketdeck://pair?h=a@b:8470&c=\(c)",                      // 用户信息
            "pocketdeck://pair?h=1.2.3.4:8470/x&c=\(c)",                // 路径
            "pocketdeck://pair?h=1.2.3.4:8470&c=abc",                   // 码太短
            "pocketdeck://pair?h=1.2.3.4:8470&c=abcdefghijklmnopqrstuvwxy1", // 非 base32
            "pocketdeck://pair?h=1.2.3.4:8470&c=\(c)&fp=abc",           // fp 太短
            "pocketdeck://pair?h=1.2.3.4:8470&c=\(c)&fp=\(String(repeating: "zz", count: 32))", // fp 非 hex
            "pocketdeck://pair?h=1.2.3.4:8470&c=\(c)&c=\(c)",           // 重复
            "pocketdeck://pair?h=1.2.3.4:8470&c",                       // 无值
        ]
        for s in bad { XCTAssertNil(PairLink(string: s), s) }
    }
}

// MARK: - Pinning

final class PinningTests: XCTestCase {
    func cert(_ b64: String) -> SecCertificate { SecCertificateCreateWithData(nil, Data(base64Encoded: b64)! as CFData)! }
    func trust(_ chain: [String]) -> SecTrust {
        var t: SecTrust?
        XCTAssertEqual(SecTrustCreateWithCertificates(chain.map(cert) as CFArray, SecPolicyCreateBasicX509(), &t), errSecSuccess)
        return t!
    }

    func testFixtureFingerprint() {
        XCTAssertEqual(Pinning.sha256Hex(Data(base64Encoded: CertFixtures.hostCA)!), CertFixtures.hostCAFingerprint)
    }
    func testHostChainAccepted() {
        let t = trust([CertFixtures.hostServer, CertFixtures.hostCA])
        XCTAssertTrue(Pinning.evaluate(t, fp: CertFixtures.hostCAFingerprint, host: "192.0.2.10"))
        XCTAssertTrue(Pinning.evaluate(trust([CertFixtures.hostServer, CertFixtures.hostCA]), fp: CertFixtures.hostCAFingerprint.uppercased(), host: "127.0.0.1"))
    }
    func testWrongFingerprintRejected() {
        // 链是真的，但 fp 指向另一张根：找不到锚点 → 拒
        XCTAssertFalse(Pinning.evaluate(trust([CertFixtures.hostServer, CertFixtures.hostCA]), fp: CertFixtures.evilCAFingerprint, host: "192.0.2.10"))
        XCTAssertFalse(Pinning.evaluate(trust([CertFixtures.hostServer, CertFixtures.hostCA]), fp: String(repeating: "0", count: 64), host: "192.0.2.10"))
    }
    func testImpostorChainRejected() {
        // 冒充者自己的 CA 链，fp 是真 Host 的：链里没有这张根 → 拒
        XCTAssertFalse(Pinning.evaluate(trust([CertFixtures.evilServer, CertFixtures.evilCA]), fp: CertFixtures.hostCAFingerprint, host: "192.0.2.10"))
        // 冒充者把真根证书也塞进链里：服务器证书不是真根签的 → 评估失败 → 拒
        XCTAssertFalse(Pinning.evaluate(trust([CertFixtures.evilServer, CertFixtures.hostCA]), fp: CertFixtures.hostCAFingerprint, host: "192.0.2.10"))
    }
    func testWrongHostRejected() {
        XCTAssertFalse(Pinning.evaluate(trust([CertFixtures.hostServer, CertFixtures.hostCA]), fp: CertFixtures.hostCAFingerprint, host: "10.9.9.9"))
    }
    func testServerOnlyChainRejected() {
        // Host 只发服务器证书（旧版）：链里找不到根 → 拒，不降级
        XCTAssertFalse(Pinning.evaluate(trust([CertFixtures.hostServer]), fp: CertFixtures.hostCAFingerprint, host: "192.0.2.10"))
    }
}

// MARK: - Keychain

final class KeychainTests: XCTestCase {
    func testCodableShape() throws {
        let c = Credentials(host: "1.2.3.4:8470", fp: "ab", deviceID: "d_1", token: "t", hostName: "Mac")
        let o = try JSONSerialization.jsonObject(with: JSONEncoder().encode(c)) as! [String: Any]
        XCTAssertEqual(Set(o.keys), ["host", "fp", "device_id", "token", "host_name"])
        XCTAssertEqual(try JSONDecoder().decode(Credentials.self, from: JSONEncoder().encode(c)), c)
    }
    func testMemoryStore() {
        let s = MemoryCredentialStore()
        XCTAssertNil(s.load())
        let c = Credentials(host: "h:1", fp: nil, deviceID: "d", token: "t", hostName: nil)
        s.save(c); XCTAssertEqual(s.load(), c)
        s.clear(); XCTAssertNil(s.load())
    }
}

// MARK: - 键盘

@MainActor
final class KeysTests: XCTestCase {
    func testTableFromBundle() {
        let t = KeyTable.shared
        XCTAssertEqual(t.keys.count, 73)
        XCTAssertEqual(t.resolve("a")?.code, 0)
        XCTAssertEqual(t.resolve("enter")?.code, 36)
        XCTAssertEqual(t.resolve("cmd")?.code, 55)
        XCTAssertEqual(t.resolve("!")?.code, 18)
        XCTAssertEqual(t.resolve("!")?.extra, [.shift])
        XCTAssertNil(t.resolve("nope"))
    }

    func testModThreeState() {
        let r = Rig(); r.pairAndWelcome()
        r.store.tapMod(.cmd)
        XCTAssertEqual(r.store.mods[.cmd], .once)
        r.sched.advance(0.2); r.store.tapMod(.cmd)
        XCTAssertEqual(r.store.mods[.cmd], .lock, "350ms 内再点 = lock")
        r.sched.advance(1); r.store.tapMod(.cmd)
        XCTAssertEqual(r.store.mods[.cmd], .off, "再点 = off")
        // 慢点两下：once → off
        r.store.tapMod(.shift); r.sched.advance(0.5); r.store.tapMod(.shift)
        XCTAssertEqual(r.store.mods[.shift], .off)
    }

    func testOnceConsumedAfterNextKeyUp_lockStays() {
        let r = Rig(); r.pairAndWelcome()
        r.store.tapMod(.cmd)                                   // once
        r.store.tapMod(.shift); r.sched.advance(0.1); r.store.tapMod(.shift)   // lock
        r.store.keyDown("c")
        XCTAssertEqual(r.store.mods[.cmd], .once, "按下时还在")
        r.store.keyUp("c")
        XCTAssertEqual(r.store.mods[.cmd], .off, "抬起后 once 清掉")
        XCTAssertEqual(r.store.mods[.shift], .lock)
        let k = r.inputs("input.key")
        XCTAssertEqual(k.map { $0["code"] as? Int }, [8, 8])
        XCTAssertEqual(k.map { $0["down"] as? Bool }, [true, false])
        XCTAssertEqual(k[0]["mods"] as? [String], ["cmd", "shift"])
        XCTAssertEqual(k[1]["mods"] as? [String], ["cmd", "shift"], "抬起用按下时的修饰")
        XCTAssertEqual(k.map { $0["rep"] as? Bool }, [false, false])
        r.store.keyDown("v"); r.store.keyUp("v")
        XCTAssertEqual(r.inputs("input.key")[2]["mods"] as? [String], ["shift"])
    }

    func testShiftedSymbolAddsShift() {
        let r = Rig(); r.pairAndWelcome()
        r.store.keyDown("?"); r.store.keyUp("?")
        let k = r.inputs("input.key")
        XCTAssertEqual(k[0]["code"] as? Int, 44)
        XCTAssertEqual(k[0]["mods"] as? [String], ["shift"])
    }

    func testAutoRepeat() {
        let r = Rig(); r.pairAndWelcome()
        r.store.keyDown("delete")
        r.sched.advance(0.399)
        XCTAssertEqual(r.inputs("input.key").count, 1)
        r.sched.advance(0.001)
        XCTAssertEqual(r.inputs("input.key").last?["rep"] as? Bool, true)
        r.sched.advance(0.06 * 5 + 0.001)
        let reps = r.inputs("input.key").filter { $0["rep"] as? Bool == true }
        XCTAssertEqual(reps.count, 6)
        r.store.keyUp("delete")
        r.sched.advance(1)
        let all = r.inputs("input.key")
        XCTAssertEqual(all.last?["down"] as? Bool, false)
        XCTAssertEqual(all.count, 8)
    }

    func testModifierKeyDownDoesNotRepeatOrConsume() {
        let r = Rig(); r.pairAndWelcome()
        r.store.tapMod(.opt)
        r.store.keyDown("cmd"); r.sched.advance(1); r.store.keyUp("cmd")
        XCTAssertEqual(r.inputs("input.key").map { $0["code"] as? Int }, [55, 55])
        XCTAssertEqual(r.store.mods[.opt], .once)
    }

    func testTypeTextChunks() {
        let r = Rig(); r.pairAndWelcome()
        r.store.typeText("你好 world\n")
        XCTAssertEqual(r.inputs("input.text").first?["s"] as? String, "你好 world\n")
        let long = String(repeating: "字", count: 4500)
        r.store.typeText(long)
        let t = r.inputs("input.text").dropFirst().map { $0["s"] as! String }
        XCTAssertEqual(t.map { $0.unicodeScalars.count }, [2000, 2000, 500])
        XCTAssertEqual(t.joined(), long)
        // 不切开字形簇（👍🏽 是两个标量）
        let emoji = String(repeating: "a", count: 1999) + "👍🏽"
        XCTAssertEqual(KeyEngine.chunks(emoji, limit: 2000).map { $0.unicodeScalars.count }, [1999, 2])
    }
}
