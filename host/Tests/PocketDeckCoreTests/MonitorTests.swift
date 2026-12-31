// SPDX-License-Identifier: BSD-2-Clause-Patent
// Derived from ThorControl d2b7c6b, Tests/telemetry_decode_test.swift. See NOTICE. Changed for PocketDeck, 2026-12: XCTest, `mon` JSON.
import CThorTelemetry
import XCTest
@testable import PocketDeckCore

/// kern.thor_telemetry 的解码：magic、版本、长度和有效位决定哪些值能上线。结构体全是造的。
final class MonitorTests: XCTestCase {
    private func bytes(_ t: thor_telemetry) -> [UInt8] { withUnsafeBytes(of: t) { Array($0) } }
    private func ok(_ raw: [UInt8]?) -> thor_telemetry? { if case .ok(let t) = KernelTelemetry.decode(raw) { return t }; return nil }
    private func refused(_ raw: [UInt8]) -> Bool { if case .refused = KernelTelemetry.decode(raw) { return true }; return false }
    private func sample(_ t: thor_telemetry) -> MonSample { var s = MonSample(); s.thor = true; s.telemetry = .ok; KernelTelemetry.apply(t, to: &s); return s }

    /// 头填好、掩码全 0、字段都是「没有」的哨兵值，跟内核清空后的样子一样
    private func blank() -> thor_telemetry {
        var t = thor_telemetry()
        let signed = MemoryLayout<thor_telemetry>.offset(of: \.sensor_mc)!
        withUnsafeMutableBytes(of: &t) { p in
            for i in 0..<signed { p[i] = 0xff }
            for i in stride(from: signed, to: p.count, by: 4) { p.storeBytes(of: Int32.min, toByteOffset: i, as: Int32.self) }
        }
        t.magic = THOR_TELEMETRY_MAGIC; t.version = UInt32(THOR_TELEMETRY_VERSION); t.size = 768; t.reads = 1; t.uptime_ms = 100_000
        t.valid = 0; t.sensor_valid = 0; t.group_valid = 0; t.cpu_valid = 0; t.domain_valid = 0; t.reserved = 0
        return t
    }
    private func full() -> thor_telemetry {
        var t = blank()
        t.valid = (1 << UInt64(THOR_TV_COUNT)) - 1
        t.sensor_valid = (1 << 48) - 1; t.group_valid = 0xffff; t.cpu_valid = 0xffff; t.domain_valid = 0xff_ffff
        t.cpu_khz = (1_555_200, 1_920_000, 2_476_800); t.cpu_vote_khz = (2_016_000, 2_803_200, 2_956_800)
        t.thermal_level = 2
        t.group_mc = (61_000, 62_000, 70_500, 58_000, 55_250, 48_000, 47_000, 46_000)
        t.gpu_busy_pm = 425; t.gpu_clock_khz = 475_000
        t.fan_rpm = 4000; t.fan_duty = 51; t.fan_never_started = 0
        t.top_fps_x10 = 590; t.top_intervals = 117; t.top_p50_us = 16_700; t.top_p90_us = 17_900; t.top_p99_us = 30_000; t.top_max_us = 33_400
        t.second_fps_x10 = 300; t.second_window_s = 10; t.second_intervals = 240; t.second_p50_ms = 38; t.second_p90_ms = 52; t.second_max_ms = 96
        t.bat_level_pct = 64; t.bat_charging = 0; t.usb_online = 0; t.bat_mv = 3912; t.bat_ma = -1610; t.bat_temp_cc = 3125
        t.sys_power_est_mw = 6300; t.sys_power_basis = UInt32(THOR_TELEMETRY_BASIS_BATTERY)
        return t
    }
    private func without(_ bits: Int...) -> MonSample { var x = full(); for b in bits { x.valid &= ~(1 << UInt64(b)) }; return sample(x) }

    func testWhatIsAccepted() {
        let good = full()
        XCTAssertEqual(MemoryLayout<thor_telemetry>.size, 768)
        XCTAssertNotNil(ok(bytes(good)))
        if case .absent = KernelTelemetry.decode(nil) {} else { XCTFail("没有 sysctl 是 absent，不是 refused") }
        var t = good; t.magic ^= 1; XCTAssertTrue(refused(bytes(t)), "magic 不对")
        for v: UInt32 in [0, 2] { t = good; t.version = v; XCTAssertTrue(refused(bytes(t)), "版本 \(v)") }
        t = good; t.size = 764; XCTAssertTrue(refused(bytes(t)), "size 字段太小")
        for n in [0, 4, 16, 224, 767] { XCTAssertTrue(refused(Array(bytes(good).prefix(n))), "只有 \(n) 字节") }
        t = good; t.size = 832
        let longer = ok(bytes(t) + [UInt8](repeating: 0xa5, count: 64)).map(sample)
        XCTAssertEqual(longer?.fan?.rpm, 4000, "以后变长了也照读前面"); XCTAssertEqual(longer?.power?.watts, 6.3)
        for b: UInt8 in [0, 0xff] { XCTAssertTrue(refused([UInt8](repeating: b, count: 768))) }
    }

    func testAllValid() {
        let s = sample(full())
        XCTAssertEqual(s.missing, []); XCTAssertEqual(s.pending, [])
        XCTAssertEqual(s.clocks, [MonClock(mhz: 1555.2, voteMHz: 2016), MonClock(mhz: 1920, voteMHz: 2803.2), MonClock(mhz: 2476.8, voteMHz: 2956.8)])
        XCTAssertEqual(s.throttle, 2)
        XCTAssertEqual(s.temps?.map(\.id), ["cpu0-2", "cpu3-6", "cpu7", "cpuss", "gpu", "modem"])
        XCTAssertEqual(s.temps?.map(\.c), [61, 62, 70.5, 58, 55.25, 48])
        XCTAssertEqual(s.gpuBusy, 0.425); XCTAssertEqual(s.gpuMHz, 475)
        XCTAssertEqual(s.fan, MonFan(rpm: 4000, dutyPct: 20, neverStarted: false))
        XCTAssertEqual(s.top, MonPace(fps: 59, p50: 16.7, p90: 17.9, max: 33.4, windowS: 2))
        XCTAssertEqual(s.bottom, MonPace(fps: 24, p50: 38, p90: 52, max: 96, windowS: 10), "帧率取同一个窗口，不用 second_fps_x10")
        XCTAssertEqual(s.battery, MonBattery(pct: 64, charging: false, external: false, mV: 3912, mA: -1610, tempC: 31.25))
        XCTAssertEqual(s.power, MonPower(watts: 6.3, basis: "battery"))
        var t = full(); t.sys_power_basis = UInt32(THOR_TELEMETRY_BASIS_USB); XCTAssertEqual(sample(t).power?.basis, "usb")
        t = full(); t.fan_never_started = 1; XCTAssertEqual(sample(t).fan?.neverStarted, true)
    }

    /// 有效位全灭：不管后面留的是哨兵、0 还是像样的旧数字，都当没有
    func testAllInvalid() {
        var zeros = thor_telemetry(); zeros.magic = THOR_TELEMETRY_MAGIC; zeros.version = 1; zeros.size = 768
        var stale = full(); stale.valid = 0; stale.sensor_valid = 0; stale.group_valid = 0; stale.cpu_valid = 0; stale.domain_valid = 0
        for (name, x) in [("哨兵", blank()), ("零", zeros), ("旧数字", stale)] {
            XCTAssertNotNil(ok(bytes(x)), name)
            let s = sample(x), j = s.json
            XCTAssertEqual(s.missing, ["temps", "fan", "throttle", "cpu_clock", "gpu_busy", "gpu_clock", "pace_top", "pace_bottom", "battery", "power"], name)
            for k in ["clocks", "throttle", "temps", "gpu", "fan", "battery", "power"] { XCTAssertTrue(j[k] is NSNull, "\(name) \(k)") }
            let p = j["pace"] as! JSONObject
            XCTAssertTrue(p["top"] is NSNull && p["bottom"] is NSNull, name)
        }
    }

    func testValidZeroIsZero() {
        var t = full()
        t.gpu_busy_pm = 0; t.fan_rpm = 0; t.fan_duty = 0; t.thermal_level = 0; t.bat_level_pct = 0; t.bat_ma = 0; t.group_mc.0 = 0
        let s = sample(t)
        XCTAssertEqual(s.gpuBusy, 0); XCTAssertEqual(s.fan?.rpm, 0); XCTAssertEqual(s.fan?.dutyPct, 0); XCTAssertEqual(s.throttle, 0)
        XCTAssertEqual(s.battery?.pct, 0); XCTAssertEqual(s.battery?.mA, 0); XCTAssertEqual(s.temps?.first?.c, 0)
    }

    func testEachBitAlone() {
        XCTAssertNil(without(THOR_TV_THERMAL_LEVEL).throttle)
        var s = without(THOR_TV_GPU_BUSY); XCTAssertNil(s.gpuBusy); XCTAssertEqual(s.gpuMHz, 475)
        s = without(THOR_TV_GPU_CLOCK); XCTAssertNil(s.gpuMHz); XCTAssertEqual(s.gpuBusy, 0.425)
        s = without(THOR_TV_FAN_RPM); XCTAssertNil(s.fan?.rpm); XCTAssertEqual(s.fan?.dutyPct, 20); XCTAssertEqual(s.missing, ["fan_rpm"])
        s = without(THOR_TV_FAN_DUTY); XCTAssertNil(s.fan?.dutyPct); XCTAssertEqual(s.fan?.rpm, 4000); XCTAssertEqual(s.missing, ["fan_duty"])
        for b in [THOR_TV_TOP_FPS, THOR_TV_TOP_INTERVALS, THOR_TV_TOP_P50, THOR_TV_TOP_P90, THOR_TV_TOP_MAX] { XCTAssertNil(without(b).top, "\(b)") }
        for b in [THOR_TV_SECOND_WINDOW, THOR_TV_SECOND_INTERVALS, THOR_TV_SECOND_P50, THOR_TV_SECOND_P90, THOR_TV_SECOND_MAX] { XCTAssertNil(without(b).bottom, "\(b)") }
        XCTAssertNil(without(THOR_TV_BAT_LEVEL).battery)
        s = without(THOR_TV_BAT_VOLTAGE); XCTAssertNil(s.battery?.mV); XCTAssertEqual(s.battery?.mA, -1610); XCTAssertEqual(s.missing, ["bat_voltage"])
        s = without(THOR_TV_BAT_CURRENT); XCTAssertNil(s.battery?.mA); XCTAssertEqual(s.missing, ["bat_current"])
        s = without(THOR_TV_BAT_TEMP); XCTAssertNil(s.battery?.tempC); XCTAssertEqual(s.missing, ["bat_temp"])
        s = without(THOR_TV_BAT_CHARGING, THOR_TV_USB_ONLINE); XCTAssertNil(s.battery?.charging); XCTAssertNil(s.battery?.external); XCTAssertEqual(s.battery?.pct, 64)
        XCTAssertNil(without(THOR_TV_SYS_POWER_EST).power)
        XCTAssertEqual(without(THOR_TV_SYS_POWER_BASIS).power, MonPower(watts: 6.3, basis: nil))
        var t = full(); t.group_valid = 0b101; XCTAssertEqual(sample(t).temps?.map(\.id), ["cpu0-2", "cpu7"])
        t = full(); t.group_valid = 0xff00; XCTAssertNil(sample(t).temps, "峰值不是当前温度")
        t = full(); t.domain_valid &= ~(1 << UInt32(THOR_TD_CLOCK * 3 + 1))
        XCTAssertEqual(sample(t).clocks?[1], MonClock(mhz: nil, voteMHz: 2803.2), "关着的簇有请求、没有实际频率")
    }

    func testStillPictureAndWarmUp() {
        var t = full(); t.top_fps_x10 = 0; t.top_intervals = 0; t.second_intervals = 0
        for b in [THOR_TV_TOP_P50, THOR_TV_TOP_P90, THOR_TV_TOP_MAX, THOR_TV_SECOND_P50, THOR_TV_SECOND_P90, THOR_TV_SECOND_MAX] { t.valid &= ~(1 << UInt64(b)) }
        var s = sample(t)
        XCTAssertNil(s.top); XCTAssertNil(s.bottom); XCTAssertTrue(s.topSource && s.bottomSource); XCTAssertEqual(s.missing, [])
        let top = (s.json["pace"] as! JSONObject)["top"] as! JSONObject
        XCTAssertEqual(top["still"] as? Bool, true); XCTAssertTrue(top["fps"] is NSNull, "静止不是 0 fps")
        s = without(THOR_TV_GPU_BUSY, THOR_TV_TOP_FPS)
        XCTAssertEqual(s.missing, ["gpu_busy", "pace_top"]); XCTAssertEqual(s.pending, [])
        s.warmingUp = true
        XCTAssertEqual(s.missing, []); XCTAssertEqual(s.pending, ["gpu_busy", "pace_top"])
    }

    func testCores() {
        let seven = ThorCores.chipCpus(count: 7, telemetry: false, model: "iPad99,9")
        let l = ThorCores.list(loads: [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7], chip: seven)
        XCTAssertEqual(l.map(\.id), Array(0...7)); XCTAssertEqual(l.filter(\.reserved).map(\.id), [6])
        XCTAssertNil(l[6].load, "保留的核没有占用，不是 0"); XCTAssertEqual(l[7].load, 0.7)
        XCTAssertEqual(l.map(\.cluster), [0, 0, 0, 1, 1, 1, 1, 2])
        XCTAssertEqual(ThorCores.chipCpus(count: 8, telemetry: true, model: "")?.count, 8)
        XCTAssertNil(ThorCores.chipCpus(count: 8, telemetry: false, model: "MacBookAir10,1"), "8 核的 M1 不是 Thor")
        XCTAssertNil(ThorCores.chipCpus(count: 7, telemetry: false, model: "VirtualMac2,1"))
        XCTAssertNil(ThorCores.chipCpus(count: 10, telemetry: false, model: ""))
        XCTAssertEqual(ThorCores.load(previous: [0, 0, 0, 0], current: [30, 20, 50, 0]), 0.5)
        XCTAssertNil(ThorCores.load(previous: [1, 1, 1, 1], current: [1, 1, 1, 1]))
        XCTAssertEqual(MonitorReader.rate(UInt32.max - 9, 10, 2), 10, "32 位计数回绕")
    }

    /// 普通 Mac：公开接口的值都在，Thor 专有的是 null，也不列进 missing
    func testPlainMac() {
        let r = MonitorReader(); r.telemetry = { nil }
        r.prime(); Thread.sleep(forTimeInterval: 0.3)
        let s = r.sample(), j = s.json
        XCTAssertTrue(JSONSerialization.isValidJSONObject(j))
        XCTAssertEqual(j["telemetry"] as? String, "absent")
        XCTAssertNotNil(s.cpu); XCTAssertNotNil(s.memory); XCTAssertNotNil(s.thermalState)
        XCTAssertLessThan(s.memory!.used, s.memory!.total)
        for k in ["clocks", "throttle", "temps", "gpu", "fan", "power"] { XCTAssertTrue(j[k] is NSNull, k) }
        if !s.thor { XCTAssertEqual(j["platform"] as? String, "mac"); XCTAssertEqual(s.missing, []) }
    }

    func testRefusedVersionIsSaid() {
        let r = MonitorReader(); r.telemetry = { [UInt8](repeating: 0, count: 768) }
        let s = r.sample()
        XCTAssertEqual(s.json["telemetry"] as? String, "refused"); XCTAssertNil(s.temps); XCTAssertTrue(s.missing.contains("temps"))
    }

    /// 没人订阅就一次都不读；退订后停
    func testReadsOnlyWhileActive() {
        let hub = MonitorHub(), lock = NSLock()
        var n = 0
        hub.reader.telemetry = { lock.withLock { n += 1 }; return nil }
        func count() -> Int { lock.withLock { n } }
        Thread.sleep(forTimeInterval: 0.6); XCTAssertEqual(count(), 0)
        pdQueue.sync { hub.setActive(true) }
        Thread.sleep(forTimeInterval: 0.8); XCTAssertEqual(count(), 1)
        pdQueue.sync { hub.setActive(false) }
        Thread.sleep(forTimeInterval: 0.3)
        let stopped = count()
        Thread.sleep(forTimeInterval: 1.5); XCTAssertEqual(count(), stopped)
        pdQueue.sync { XCTAssertNil(hub.last) }
    }
}
