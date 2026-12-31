import XCTest
@testable import PocketDeckCore

/// 性能档（§17）：假的内核读写
final class PerfTests: XCTestCase {
    func testSetSaveRestoreAndFailure() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pd-perf-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func host() -> PDHost {
            let h = PDHost(config: .fromEnvironment(["PD_DATA_DIR": dir.path, "PD_INJECTOR": "record"]))
            h.devices = DeviceStore(url: h.config.devicesFile); h.settings = SettingsStore(url: h.config.settingsFile)
            return h
        }
        var kernel: Int32? = nil, accept = true, written = [Int32]()
        func wire(_ h: PDHost) {
            h.perf.read = { kernel }
            h.perf.write = { written.append($0); if accept { kernel = $0 }; return accept }
        }
        let h = host(); wire(h)
        h.perfLook(); XCTAssertNil(h.perf.mode, "没有接口就不显示")
        XCTAssertFalse(h.perfSet("quiet")); XCTAssertEqual(written, [])
        kernel = 0
        h.perfLook(); XCTAssertEqual(h.perf.mode, "balanced"); XCTAssertEqual(written, [], "没存过就不写")
        XCTAssertTrue(h.perfSet("quiet")); XCTAssertEqual(kernel, 1)
        XCTAssertFalse(h.perfSet("turbo")); XCTAssertEqual(kernel, 1)
        accept = false
        XCTAssertFalse(h.perfSet("performance")); XCTAssertEqual(h.perf.mode, "quiet", "没切成就显示真实的档")
        accept = true; kernel = 0; written = []     // 重启后内核回到平衡
        let again = host(); wire(again)
        again.perfLook(); XCTAssertEqual(written, [1]); XCTAssertEqual(again.perf.mode, "quiet", "恢复的是最后一次切成的档")
        kernel = 2
        again.perfLook(); XCTAssertEqual(again.perf.mode, "performance", "别处改了就跟着显示"); XCTAssertEqual(written, [1])
    }
}
