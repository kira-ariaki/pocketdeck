import XCTest
@testable import PocketDeckCore

/// 控制口 `pair.local`（§11）。不起监听端口，直接调 handleControl。
final class PairLocalTests: XCTestCase {
    var dir: URL!
    var host: PDHost!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("pd-local-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        host = PDHost(config: .fromEnvironment(["PD_DATA_DIR": dir.path, "PD_PORT": "28610", "PD_INJECTOR": "record"]))
        host.devices = DeviceStore(url: host.config.devicesFile)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testTwiceKeepsOneLocalAndOthers() throws {
        // 同名但没有标记的设备：不能被当成本机壳撤掉
        host.devices.add(DeviceRecord(deviceId: "d_phone", name: "Thor 下屏", tokenSHA256: "00", scopes: ["input"], created: 1, lastSeen: 1))
        let a = host.handleControl(["cmd": "pair.local", "name": "Thor 下屏"])
        // 换个名字再领：旧的那条照样要撤
        let b = host.handleControl(["cmd": "pair.local", "name": "改名了"])
        for r in [a, b] {
            XCTAssertEqual(r["ok"] as? Bool, true)
            XCTAssertEqual(r["host"] as? String, "127.0.0.1:28610")
            XCTAssertTrue(r["fp"] is NSNull, "没有自签根证书时 fp 为 null")
        }
        let ida = try XCTUnwrap(a["device_id"] as? String), idb = try XCTUnwrap(b["device_id"] as? String)
        XCTAssertEqual(host.devices.devices.map(\.deviceId), ["d_phone", idb])
        XCTAssertEqual(host.devices.devices.filter(\.local).map(\.deviceId), [idb])
        XCTAssertNil(host.devices.verify(deviceId: ida, token: a["token"] as! String), "旧凭据作废")
        XCTAssertEqual(host.devices.verify(deviceId: idb, token: b["token"] as! String)?.scopes, defaultScopes)
        // 标记能存盘再读回来（Host 重启后仍认得哪条是本机壳）
        let again = DeviceStore(url: host.config.devicesFile)
        XCTAssertEqual(again.devices.filter(\.local).map(\.deviceId), [idb])
    }

    func testOldDevicesFileStillLoads() throws {
        let old = #"[{"created":5,"device_id":"d_old","last_seen":6,"name":"iPhone","scopes":["input"],"token_sha256":"ab"}]"#
        try Data(old.utf8).write(to: host.config.devicesFile)
        let s = DeviceStore(url: host.config.devicesFile)
        XCTAssertEqual(s.devices.count, 1)
        XCTAssertFalse(s.devices[0].local)
        XCTAssertNil(s.devices[0].json["local"], "普通设备不写这个字段")
        XCTAssertNil(s.devices[0].publicJSON["local"])
    }

    func testBadName() {
        for r: JSONObject in [["cmd": "pair.local"], ["cmd": "pair.local", "name": "  "], ["cmd": "pair.local", "name": 3]] {
            XCTAssertEqual(host.handleControl(r)["error"] as? String, "bad_args")
        }
        XCTAssertTrue(host.devices.devices.isEmpty)
    }
}
