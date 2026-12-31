// 端到端：真 Session（URLSessionWebSocketTask + 指纹校验）连 Mac 上的测试 Host。
// 只在设了 PD_E2E_HOST 时跑。控制口靠同一个二进制的 ctl 子命令。
//   PD_E2E_HOST=192.0.2.10:48470  （必填，只用来开关本测试并核对 app_url 的 h）
//   PD_E2E_DATA=/tmp/pd-a-48470       （Host 的 PD_DATA_DIR）
//   PD_E2E_BIN=<PocketDeck 二进制>    （默认 ~/Projects/pocketdeck/host/build/PocketDeck.app/Contents/MacOS/PocketDeck）
// 钥匙串用内存实现，不碰真钥匙串。
import XCTest
@testable import DeckCore

@MainActor
final class E2ETests: XCTestCase {
    var hostPort = ""
    var dataDir = ""
    var bin = ""

    override func setUp() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let h = env["PD_E2E_HOST"], !h.isEmpty else { throw XCTSkip("PD_E2E_HOST 没设，跳过端到端") }
        hostPort = h
        dataDir = env["PD_E2E_DATA"] ?? "/tmp/pd-a-48470"
        bin = env["PD_E2E_BIN"] ?? (NSHomeDirectory() + "/Projects/pocketdeck/host/build/PocketDeck.app/Contents/MacOS/PocketDeck")
    }

    func ctl(_ cmd: [String: Any]) throws -> [String: Any] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["ctl", WireCodec.encode(cmd)!]
        var env = ProcessInfo.processInfo.environment
        env["PD_DATA_DIR"] = dataDir
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let s = String(data: d, encoding: .utf8) ?? ""
        return try XCTUnwrap(WireCodec.decode(s.trimmingCharacters(in: .whitespacesAndNewlines)), "ctl 输出：\(s)")
    }

    /// 转主 runloop 直到条件成立
    func waitUntil(_ what: String, _ timeout: Double = 10, _ cond: () -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(cond(), "等不到：\(what)")
    }
    func pump(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }

    func makeStore(_ creds: MemoryCredentialStore) -> DeckStore {
        DeckDeps.testOverride = {
            DeckDeps(creds: creds, scheduler: MainQueueScheduler(),
                     nowMs: { Date().timeIntervalSince1970 * 1000 },
                     uptime: { ProcessInfo.processInfo.systemUptime },
                     makeTransport: { URLSessionTransport(hostPort: $0.host, fp: $0.fp) })
        }
        defer { DeckDeps.testOverride = nil }
        return DeckStore(platform: "macos")
    }

    func testPairInputReconnect() throws {
        let creds = MemoryCredentialStore()
        let store = makeStore(creds)
        store.setScreen(w: 1240, h: 1080, scale: 2, maxTouch: 10)

        // 1. 配对
        let pn = try ctl(["cmd": "pair.new"])
        let appURL = try XCTUnwrap(pn["app_url"] as? String)
        let link = try XCTUnwrap(PairLink(string: appURL), appURL)
        XCTAssertEqual(link.host, hostPort)
        XCTAssertNotNil(link.fp)
        store.handle(url: URL(string: appURL)!)
        waitUntil("pair.pending") { if case .awaitingApproval = store.conn { return true }; return false }
        XCTAssertEqual(try ctl(["cmd": "pair.approve"])["ok"] as? Bool, true)
        waitUntil("connected") { store.conn == .connected }
        let c = try XCTUnwrap(creds.value)
        XCTAssertEqual(c.host, hostPort); XCTAssertEqual(c.fp, link.fp)
        XCTAssert(c.deviceID.hasPrefix("d_"))
        XCTAssertNotNil(store.host)
        waitUntil("panel.snapshot") { store.deck != nil }
        waitUntil("pong → rtt") { store.rttMs != nil }

        let since = (try ctl(["cmd": "events"])["next"] as? Int) ?? 1

        // 2. 一次 move、一次左键点击（触控板）、一个 cmd+c（修饰键 once + c）
        var t = ProcessInfo.processInfo.systemUptime
        store.touchDown(id: 1, x: 100, y: 100, t: t)
        for i in 1...5 { t += 0.016; store.touchMove(id: 1, x: 100 + Double(i) * 6, y: 100, t: t) }
        t += 0.016; store.touchUp(id: 1, t: t, cancelled: false)
        pump(0.4)   // 隔开，免得下一下被当成「点一下再按住」
        t = ProcessInfo.processInfo.systemUptime
        store.touchDown(id: 2, x: 120, y: 100, t: t)
        store.touchUp(id: 2, t: t + 0.05, cancelled: false)
        store.tapMod(.cmd)
        store.keyDown("c"); store.keyUp("c")
        XCTAssertEqual(store.mods[.cmd], .off)

        var evs: [[String: Any]] = []
        waitUntil("Host 记到 key 抬起", 5) {
            evs = ((try? self.ctl(["cmd": "events", "since": since]))?["events"] as? [[String: Any]]) ?? []
            return evs.contains { $0["kind"] as? String == "key" && $0["down"] as? Bool == false }
        }
        let mine = evs.filter { $0["device"] as? String == c.deviceID }
        print("E2E events:", mine.map { WireCodec.encode($0) ?? "" }.joined(separator: "\n"))
        let moves = mine.filter { $0["kind"] as? String == "move" }
        XCTAssertGreaterThanOrEqual(moves.count, 1)
        XCTAssertGreaterThan(moves.reduce(0) { $0 + (WireCodec.num($1["dx"]) ?? 0) }, 30)
        let buttons = mine.filter { $0["kind"] as? String == "button" }
            .map { "\($0["button"] as? String ?? ""):\(($0["down"] as? Bool) == true ? "down" : "up")" }
        XCTAssertEqual(buttons, ["left:down", "left:up"])
        let keys = mine.filter { $0["kind"] as? String == "key" }
        XCTAssertEqual(keys.map { $0["code"] as? Int }, [8, 8])
        XCTAssertEqual(keys.map { $0["down"] as? Bool }, [true, false])
        XCTAssert(keys.allSatisfy { $0["mods"] as? [String] == ["cmd"] })

        // 3. 按住一个键时进后台：先 release_all 再断 → Host 补发抬起；之后重连用钥匙串里的 token 鉴权
        store.keyDown("a")
        store.setActive(false)
        waitUntil("Host 侧连接归零") { ((try? self.ctl(["cmd": "status"]))?["connections"] as? Int) == 0 }
        let rel = ((try ctl(["cmd": "events", "since": since]))["events"] as? [[String: Any]]) ?? []
        XCTAssert(rel.contains { $0["kind"] as? String == "key" && $0["code"] as? Int == 0 && $0["down"] as? Bool == false && $0["release"] as? Bool == true },
                  "按住的 a 被 Host 补发抬起")
        XCTAssertEqual(((try ctl(["cmd": "keystate"]))["devices"] as? [String: Any])?.count ?? 0, 0, "没有卡住的键")
        XCTAssertNotEqual(store.conn, .connected)
        XCTAssertEqual(creds.value, c, "断开不清钥匙串")
        store.setActive(true)
        waitUntil("token 重连") { store.conn == .connected }
        XCTAssertEqual(try ctl(["cmd": "status"])["connections"] as? Int, 1)
        XCTAssertEqual(store.pairedHostName, store.host?.name)
        // 重连后输入照常
        store.typeText("e2e")
        waitUntil("text 事件", 5) {
            let e = ((try? self.ctl(["cmd": "events", "since": since]))?["events"] as? [[String: Any]]) ?? []
            return e.contains { $0["kind"] as? String == "text" && $0["s"] as? String == "e2e" }
        }
        store.unpair()
        waitUntil("unpair 断开") { ((try? self.ctl(["cmd": "status"]))?["connections"] as? Int) == 0 }
    }

    /// 钥匙串里的 fp 不对：TLS 阶段就拒，Host 上看不到鉴权连接，钥匙串不被清（不是鉴权失败）
    func testWrongFingerprintRefused() throws {
        let creds = MemoryCredentialStore(Credentials(host: hostPort, fp: String(repeating: "ab", count: 32),
                                                      deviceID: "d_nope", token: "nope", hostName: nil))
        let store = makeStore(creds)
        store.setActive(true)
        waitUntil("进入重连") { if case .reconnecting = store.conn { return true }; return false }
        pump(1.0)
        XCTAssertNotEqual(store.conn, .connected)
        XCTAssertEqual(try ctl(["cmd": "status"])["connections"] as? Int, 0)
        XCTAssertNotNil(creds.value)
        store.setActive(false)
    }
}
