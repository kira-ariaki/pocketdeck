// SPDX-License-Identifier: BSD-2-Clause-Patent
// Copyright (c) 2026, UniXNU contributors. Copyright (c) 2026, OPPO Pad Mini (OPD2515) Native macOS Port contributors.
// Derived from ThorControl d2b7c6b, Sources/Thor/ThorTelemetryProvider.swift and ThorCore.swift. See NOTICE and LICENSES/.
// Changed for PocketDeck, 2026-12: readings become the `mon` message, battery voltage/current/temperature added,
// a frame counter of another device dropped, the Thor core layout needs more evidence than a CPU count of 8.
//
// 硬件监视（protocol.md §13）。每个值都可以没有：nil = 没有来源，线上是 null，绝不拿 0 顶替。
import CThorTelemetry
import CoreGraphics
import Darwin
import Foundation
import IOKit
import IOKit.ps

public struct MonCore: Equatable {
    public var id: Int
    public var cluster: Int?          // 0 cpu0-2，1 cpu3-6，2 cpu7；普通 Mac 为 nil
    public var load: Double?
    public var reserved = false       // 核在，但 macOS 没用它（Thor 以 7 核启动时的 cpu6）
}
public struct MonClock: Equatable { public var mhz: Double?; public var voteMHz: Double? }
public struct MonMemory: Equatable { public var total: UInt64; public var used: UInt64; public var compressed: UInt64; public var swap: UInt64? }
public struct MonFan: Equatable { public var rpm: Int?; public var dutyPct: Double?; public var neverStarted = false }
public struct MonPace: Equatable { public var fps: Double; public var p50: Double; public var p90: Double; public var max: Double; public var windowS: Int }
public struct MonBattery: Equatable {
    public var pct: Int; public var charging: Bool?; public var external: Bool?
    public var mV: Int?; public var mA: Int?; public var tempC: Double?
}
/// 内核的估计值，不是测量
public struct MonPower: Equatable { public var watts: Double; public var basis: String? }
public struct MonNet: Equatable { public var rx: Double; public var tx: Double; public var interfaces: [String] }

public struct MonSample {
    public enum Telemetry: String { case absent, refused, ok }
    public var thor = false
    public var telemetry = Telemetry.absent
    public var cores: [MonCore] = []
    public var cpu: Double?
    public var clocks: [MonClock]?
    public var memory: MonMemory?
    public var net: MonNet?
    public var thermalState: Int?         // ProcessInfo.ThermalState 0…3
    public var throttle: Int?             // 0…4
    public var temps: [(id: String, c: Double)]?
    public var gpuBusy: Double?
    public var gpuMHz: Int?
    public var fan: MonFan?
    /// source：数据源在；pace 为 nil 而 source 为 true = 画面静止
    public var topSource = false, bottomSource = false
    public var top: MonPace?, bottom: MonPace?
    public var topHz: Int?, bottomHz: Int?
    public var battery: MonBattery?
    public var power: MonPower?
    /// 内核只在有人读时采样，头几秒 GPU 占用和上屏帧步调还没有
    public var warmingUp = false
    public var volume: (level: Double, muted: Bool?)?

    public init() {}

    /// 还在攒的窗口值
    public var pending: [String] {
        guard warmingUp else { return [] }
        return (gpuBusy == nil ? ["gpu_busy"] : []) + (topSource ? [] : ["pace_top"])
    }
    /// 没有来源的项目。普通 Mac 本来就没有这些，不列。
    public var missing: [String] {
        guard thor else { return [] }
        var o: [String] = []
        if temps == nil { o.append("temps") }
        if fan == nil { o.append("fan") } else {
            if fan?.rpm == nil { o.append("fan_rpm") }
            if fan?.dutyPct == nil { o.append("fan_duty") }
        }
        if throttle == nil { o.append("throttle") }
        if clocks == nil { o.append("cpu_clock") }
        if gpuBusy == nil { o.append("gpu_busy") }
        if gpuMHz == nil { o.append("gpu_clock") }
        if !topSource { o.append("pace_top") }
        if !bottomSource { o.append("pace_bottom") }
        if battery == nil { o.append("battery") } else {
            if battery?.mV == nil { o.append("bat_voltage") }
            if battery?.mA == nil { o.append("bat_current") }
            if battery?.tempC == nil { o.append("bat_temp") }
        }
        if power == nil { o.append("power") }
        return o.filter { !pending.contains($0) }
    }

    /// 线上格式（§13）
    public var json: JSONObject {
        func n(_ v: Any?) -> Any { v ?? NSNull() }
        func r(_ v: Double?, _ digits: Double = 1000) -> Any { v.flatMap { $0.isFinite ? ($0 * digits).rounded() / digits : nil } ?? NSNull() }
        func pace(_ src: Bool, _ p: MonPace?, _ hz: Int?) -> Any {
            guard src else { return NSNull() }
            var o: JSONObject = ["hz": n(hz), "still": p == nil]
            for (k, v) in [("fps", p?.fps), ("p50", p?.p50), ("p90", p?.p90), ("max", p?.max)] { o[k] = r(v, 100) }
            o["window_s"] = n(p?.windowS)
            return o
        }
        var o: JSONObject = ["type": "mon", "platform": thor ? "thor" : "mac", "telemetry": telemetry.rawValue, "ts": nowMs()]
        o["cpu"] = r(cpu)
        o["cores"] = cores.map { ["id": $0.id, "cluster": n($0.cluster), "load": r($0.load), "reserved": $0.reserved] as JSONObject }
        o["clocks"] = n(clocks?.map { ["mhz": r($0.mhz, 1), "vote_mhz": r($0.voteMHz, 1)] as JSONObject })
        o["mem"] = n(memory.map { ["total": Double($0.total), "used": Double($0.used), "compressed": Double($0.compressed),
                                   "swap": n($0.swap.map(Double.init))] as JSONObject })
        o["net"] = n(net.map { ["rx": r($0.rx, 1), "tx": r($0.tx, 1), "ifs": $0.interfaces] as JSONObject })
        o["thermal"] = n(thermalState)
        o["throttle"] = n(throttle)
        o["temps"] = n(temps?.map { ["id": $0.id, "c": r($0.c, 10)] as JSONObject })
        o["gpu"] = gpuBusy == nil && gpuMHz == nil ? NSNull() : ["busy_est": r(gpuBusy), "vote_mhz": n(gpuMHz)] as JSONObject
        o["fan"] = n(fan.map { ["rpm": n($0.rpm), "duty": r($0.dutyPct, 10), "never_started": $0.neverStarted] as JSONObject })
        o["pace"] = ["top": pace(topSource, top, topHz), "bottom": pace(bottomSource, bottom, bottomHz)] as JSONObject
        o["battery"] = n(battery.map { ["pct": $0.pct, "charging": n($0.charging), "external": n($0.external),
                                        "mv": n($0.mV), "ma": n($0.mA), "temp": r($0.tempC, 100)] as JSONObject })
        o["power"] = n(power.map { ["est_w": r($0.watts, 100), "basis": n($0.basis)] as JSONObject })
        o["volume"] = n(volume.map { ["level": r($0.level), "muted": n($0.muted)] as JSONObject })
        o["pending"] = pending
        o["missing"] = missing
        return o
    }
}

// MARK: - SM8550 的核

enum ThorCores {
    static let watchdogCpu = 6
    /// 系统报几个处理器 → 芯片上的核号。7 个 = cpu0…5 和 cpu7。
    /// 8 核的普通 Mac 很多，光凭 8 认不出来，要有 Thor 的内核遥测才算；7 核的 Mac 没有，虚拟机除外。
    static func chipCpus(count: Int, telemetry: Bool, model: String) -> [Int]? {
        switch count {
        case 8 where telemetry: return Array(0...7)
        case 7 where telemetry || !model.hasPrefix("VirtualMac"): return (0...7).filter { $0 != watchdogCpu }
        default: return nil
        }
    }
    static func cluster(_ cpu: Int) -> Int { cpu <= 2 ? 0 : (cpu <= 6 ? 1 : 2) }
    static func list(loads: [Double?], chip: [Int]?) -> [MonCore] {
        guard let chip else { return loads.enumerated().map { MonCore(id: $0.offset, cluster: nil, load: $0.element) } }
        return (0...7).map { cpu in
            let i = chip.firstIndex(of: cpu)
            return MonCore(id: cpu, cluster: cluster(cpu), load: i.flatMap { $0 < loads.count ? loads[$0] : nil }, reserved: i == nil)
        }
    }
    /// 两次计数（user、system、idle、nice）之间的占用；没走过一个 tick 为 nil
    static func load(previous p: [UInt32], current c: [UInt32]) -> Double? {
        guard p.count == 4, c.count == 4 else { return nil }
        let d = zip(c, p).map { UInt64($0 &- $1) }, total = d.reduce(0, +)
        return total == 0 ? nil : Double(total - d[2]) / Double(total)
    }
}

// MARK: - 内核遥测

enum KernelTelemetry {
    case absent, refused, ok(thor_telemetry)

    static func readSysctl() -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: 16 * 1024), n = buf.count
        guard sysctlbyname(THOR_TELEMETRY_SYSCTL, &buf, &n, nil, 0) == 0, n > 0 else { return nil }
        return Array(buf[0..<n])
    }

    /// 认版本 1；以后内核在后面加字段也照读前 768 字节（thor_telemetry_ok）
    static func decode(_ raw: [UInt8]?) -> KernelTelemetry {
        guard let raw else { return .absent }
        var t = thor_telemetry()
        withUnsafeMutableBytes(of: &t) { $0.copyBytes(from: raw.prefix($0.count)) }
        return thor_telemetry_ok(&t, UInt64(raw.count)) != 0 ? .ok(t) : .refused
    }

    /// 只抄有效位为 1 的字段
    static func apply(_ telemetry: thor_telemetry, to s: inout MonSample) {
        var t = telemetry
        func has(_ bits: Int...) -> Bool { bits.allSatisfy { thor_telemetry_has(&t, UInt32($0)) != 0 } }
        func domain(_ kind: Int, _ d: Int) -> Bool { thor_telemetry_has_domain(&t, UInt32(kind), UInt32(d)) != 0 }

        let run = [t.cpu_khz.0, t.cpu_khz.1, t.cpu_khz.2], vote = [t.cpu_vote_khz.0, t.cpu_vote_khz.1, t.cpu_vote_khz.2]
        let clocks = (0..<3).map { d in
            MonClock(mhz: domain(THOR_TD_CLOCK, d) ? Double(run[d]) / 1000 : nil, voteMHz: domain(THOR_TD_VOTE, d) ? Double(vote[d]) / 1000 : nil)
        }
        s.clocks = clocks.contains { $0.mhz != nil || $0.voteMHz != nil } ? clocks : nil
        s.throttle = has(THOR_TV_THERMAL_LEVEL) ? Int(t.thermal_level) : nil

        // 第 6（其他）、7（没名字）组不显示
        let g = t.group_mc
        let temps = [("cpu0-2", g.0), ("cpu3-6", g.1), ("cpu7", g.2), ("cpuss", g.3), ("gpu", g.4), ("modem", g.5)].enumerated()
            .filter { t.group_valid & (1 << UInt32($0.offset)) != 0 }.map { (id: $0.element.0, c: Double($0.element.1) / 1000) }
        s.temps = temps.isEmpty ? nil : temps

        s.gpuBusy = has(THOR_TV_GPU_BUSY) ? Double(t.gpu_busy_pm) / 1000 : nil
        s.gpuMHz = has(THOR_TV_GPU_CLOCK) ? Int(t.gpu_clock_khz / 1000) : nil

        let fan = MonFan(rpm: has(THOR_TV_FAN_RPM) ? Int(t.fan_rpm) : nil, dutyPct: has(THOR_TV_FAN_DUTY) ? Double(t.fan_duty) * 100 / 255 : nil,
                         neverStarted: has(THOR_TV_FAN_START) && t.fan_never_started == 1)
        s.fan = fan.rpm != nil || fan.dutyPct != nil || fan.neverStarted ? fan : nil

        // 窗口里不到两帧：有帧率、没有间隔 = 画面静止
        s.topSource = has(THOR_TV_TOP_FPS)
        if has(THOR_TV_TOP_FPS, THOR_TV_TOP_INTERVALS, THOR_TV_TOP_P50, THOR_TV_TOP_P90, THOR_TV_TOP_MAX), t.top_intervals > 0 {
            s.top = MonPace(fps: Double(t.top_fps_x10) / 10, p50: Double(t.top_p50_us) / 1000, p90: Double(t.top_p90_us) / 1000,
                            max: Double(t.top_max_us) / 1000, windowS: 2)
        }
        // 下屏帧率用同一个窗口的间隔数算，second_fps_x10 是另一个窗口的
        s.bottomSource = has(THOR_TV_SECOND_INTERVALS)
        if has(THOR_TV_SECOND_WINDOW, THOR_TV_SECOND_INTERVALS, THOR_TV_SECOND_P50, THOR_TV_SECOND_P90, THOR_TV_SECOND_MAX),
           t.second_window_s > 0, t.second_intervals > 0 {
            s.bottom = MonPace(fps: Double(t.second_intervals) / Double(t.second_window_s), p50: Double(t.second_p50_ms),
                               p90: Double(t.second_p90_ms), max: Double(t.second_max_ms), windowS: Int(t.second_window_s))
        }

        if has(THOR_TV_BAT_LEVEL) {
            s.battery = MonBattery(pct: Int(t.bat_level_pct), charging: has(THOR_TV_BAT_CHARGING) ? t.bat_charging != 0 : nil,
                                   external: has(THOR_TV_USB_ONLINE) ? t.usb_online != 0 : nil, mV: has(THOR_TV_BAT_VOLTAGE) ? Int(t.bat_mv) : nil,
                                   mA: has(THOR_TV_BAT_CURRENT) ? Int(t.bat_ma) : nil, tempC: has(THOR_TV_BAT_TEMP) ? Double(t.bat_temp_cc) / 100 : nil)
        } else { s.battery = nil }
        if has(THOR_TV_SYS_POWER_EST) {
            let basis = has(THOR_TV_SYS_POWER_BASIS) ? Int(t.sys_power_basis) : 0
            s.power = MonPower(watts: Double(t.sys_power_est_mw) / 1000,
                               basis: basis == THOR_TELEMETRY_BASIS_BATTERY ? "battery" : (basis == THOR_TELEMETRY_BASIS_USB ? "usb" : nil))
        }
    }
}

// MARK: - 采样

/// 一次读一整套。有上一次的计数才有差值，所以是 class；只在 MonitorHub 的队列上用。
final class MonitorReader {
    /// 遥测从哪读。测试换成假的；PD_TELEMETRY_FILE 换成文件
    var telemetry: () -> [UInt8]? = KernelTelemetry.readSysctl
    private(set) var telemetryReads = 0
    private var ticks: [[UInt32]] = []
    private var net: [String: (rx: UInt32, tx: UInt32)] = [:], netAt = 0.0
    private var since: Double?, last = 0.0
    static let model: String = {
        var n = 0
        sysctlbyname("hw.model", nil, &n, nil, 0)
        var b = [CChar](repeating: 0, count: max(n, 1))
        sysctlbyname("hw.model", &b, &n, nil, 0)
        return String(cString: b)
    }()

    /// 开始订阅时调：记下计数的起点，丢掉上次订阅留下的
    func prime() {
        ticks = Self.cpuTicks() ?? []
        net = Self.netCounters() ?? [:]
        netAt = monoSec()
    }

    func sample() -> MonSample {
        var s = MonSample()
        let now = monoSec()
        telemetryReads += 1
        let kernel = KernelTelemetry.decode(telemetry())
        s.battery = Self.battery()
        switch kernel {
        case .ok(let t):
            // 内核在最后一次读之后 10 秒停止采样
            if since == nil || now - last > 10 { since = now }
            last = now
            s.telemetry = .ok
            s.warmingUp = now - (since ?? now) < 4
            KernelTelemetry.apply(t, to: &s)
        case .refused: s.telemetry = .refused
        case .absent: break
        }
        let cur = Self.cpuTicks() ?? []
        let loads = cur.enumerated().map { i, t in ticks.count == cur.count ? ThorCores.load(previous: ticks[i], current: t) : nil }
        ticks = cur
        let chip = ThorCores.chipCpus(count: cur.count, telemetry: s.telemetry != .absent, model: Self.model)
        s.thor = chip != nil || s.telemetry != .absent
        s.cores = ThorCores.list(loads: loads, chip: chip)
        let known = loads.compactMap { $0 }
        s.cpu = known.isEmpty ? nil : known.reduce(0, +) / Double(known.count)
        s.memory = Self.memory()
        s.net = readNet(now: now)
        s.thermalState = ProcessInfo.processInfo.thermalState.rawValue
        if s.thor { (s.topHz, s.bottomHz) = Self.refreshRates(DisplayInfo.active()) }
        s.volume = OutputVolume.read()
        return s
    }

    static func cpuTicks() -> [[UInt32]]? {
        var count: natural_t = 0, info: processor_info_array_t?, n: mach_msg_type_number_t = 0
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &info, &n) == KERN_SUCCESS, let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)), vm_size_t(Int(n) * MemoryLayout<integer_t>.stride)) }
        return (0..<Int(count)).map { c in (0..<4).map { UInt32(bitPattern: info[c * Int(CPU_STATE_MAX) + $0]) } }
    }

    /// 已用 = 应用内存（匿名减可清除）+ 联动 + 压缩，跟活动监视器的「已使用内存」一样算
    static func memory() -> MonMemory? {
        var vm = vm_statistics64_data_t()
        var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let rc = withUnsafeMutablePointer(to: &vm) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(host, HOST_VM_INFO64, $0, &n) }
        }
        guard rc == KERN_SUCCESS else { return nil }
        let page = UInt64(vm_kernel_page_size)
        let anonymous = UInt64(vm.internal_page_count), purgeable = UInt64(vm.purgeable_count), compressed = UInt64(vm.compressor_page_count)
        let app = anonymous > purgeable ? anonymous - purgeable : 0
        var swap = xsw_usage(), size = MemoryLayout<xsw_usage>.size
        let hasSwap = sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0
        return MonMemory(total: ProcessInfo.processInfo.physicalMemory, used: (app + UInt64(vm.wire_count) + compressed) * page,
                         compressed: compressed * page, swap: hasSwap ? swap.xsu_used : nil)
    }

    static func netCounters() -> [String: (rx: UInt32, tx: UInt32)]? {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return nil }
        defer { freeifaddrs(head) }
        var cur: [String: (rx: UInt32, tx: UInt32)] = [:]
        var p = head
        while let i = p {
            defer { p = i.pointee.ifa_next }
            let name = String(cString: i.pointee.ifa_name)
            guard name.hasPrefix("en"), Int32(i.pointee.ifa_flags) & IFF_RUNNING != 0,
                  let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_LINK), let d = i.pointee.ifa_data else { continue }
            let data = d.assumingMemoryBound(to: if_data.self).pointee
            cur[name] = (data.ifi_ibytes, data.ifi_obytes)
        }
        return cur
    }

    /// if_data 的计数是 32 位的，会回绕
    static func rate(_ previous: UInt32, _ current: UInt32, _ seconds: Double) -> Double {
        seconds > 0 ? Double(current &- previous) / seconds : 0
    }

    private func readNet(now: Double) -> MonNet? {
        guard let cur = Self.netCounters(), !cur.isEmpty else { return nil }
        defer { net = cur; netAt = now }
        guard netAt > 0, now > netAt else { return nil }
        var rx = 0.0, tx = 0.0, names: [String] = []
        for (name, v) in cur {
            guard let o = net[name] else { continue }
            rx += Self.rate(o.rx, v.rx, now - netAt); tx += Self.rate(o.tx, v.tx, now - netAt)
            if v.rx != 0 || v.tx != 0 { names.append(name) }
        }
        return names.isEmpty ? nil : MonNet(rx: rx, tx: tx, interfaces: names.sorted())
    }

    /// 普通 Mac 的电池。电压、电流读 AppleSmartBattery；它的温度单位没有文档，不用。
    static func battery() -> MonBattery? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let top = d[kIOPSMaxCapacityKey] as? Int, top > 0 else { continue }
            var b = MonBattery(pct: Int((Double(cur) / Double(top) * 100).rounded()), charging: d[kIOPSIsChargingKey] as? Bool,
                               external: (d[kIOPSPowerSourceStateKey] as? String).map { $0 == kIOPSACPowerValue })
            let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
            if s != 0 {
                func int(_ k: String) -> Int? {
                    (IORegistryEntryCreateCFProperty(s, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber).map { Int($0.int64Value) }
                }
                b.mV = int("Voltage").flatMap { $0 > 0 ? $0 : nil }
                b.mA = int("Amperage")
                IOObjectRelease(s)
            }
            return b
        }
        return nil
    }

    /// 下屏按长宽比认（1240×1080 的各个模式比例都一样）；系统不报刷新率（0）就是 nil
    static func refreshRates(_ displays: [DisplayInfo]) -> (Int?, Int?) {
        func hz(_ d: DisplayInfo?) -> Int? {
            guard let d, let r = CGDisplayCopyDisplayMode(d.id)?.refreshRate, r > 0 else { return nil }
            return Int(r.rounded())
        }
        func isBottom(_ d: DisplayInfo) -> Bool { d.bounds.height > 0 && abs(d.bounds.width / d.bounds.height - 1240.0 / 1080) < 0.01 }
        return (hz(displays.first { !isBottom($0) }), hz(displays.first(where: isBottom)))
    }
}

/// 有人订阅才每秒采一次；没人订阅就完全停（读一次 sysctl 会让内核开始采样）。
/// 采样在自己的队列上，不占处理输入的 pdQueue。`setActive`、`last` 在 pdQueue 上用。
final class MonitorHub {
    static let every = 1.0
    let reader = MonitorReader()
    /// 在 pdQueue 上回调
    var onSample: (JSONObject) -> Void = { _ in }
    private(set) var active = false
    private(set) var last: (at: Double, json: JSONObject)?
    private let queue = DispatchQueue(label: "me.ariaki.pocketdeck.monitor", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var generation = 0
    private(set) var reads = 0

    func setActive(_ on: Bool) {
        guard on != active else { return }
        active = on
        generation += 1
        timer?.cancel(); timer = nil
        last = nil
        guard on else { return }
        let gen = generation
        queue.async { [reader] in reader.prime() }
        let t = DispatchSource.makeTimerSource(queue: queue)
        // 差值要隔一小段才有，第一条晚 0.3 秒发
        t.schedule(deadline: .now() + 0.3, repeating: Self.every)
        t.setEventHandler { [weak self, reader] in
            let json = reader.sample().json, n = reader.telemetryReads
            pdQueue.async {
                guard let self else { return }
                self.reads = n
                guard self.active, self.generation == gen else { return }
                self.last = (monoSec(), json)
                self.onSample(json)
            }
        }
        t.resume()
        timer = t
    }
}

extension PDHost {
    func monSubscribers() -> [Session] { authedSessions().filter { $0.monSubscribed } }

    func startMonitor() {
        if let f = config.telemetryFile { monitor.reader.telemetry = { (try? Data(contentsOf: URL(fileURLWithPath: f))).map { [UInt8]($0) } } }
        monitor.onSample = { [weak self] json in
            guard let self else { return }
            let text = jsonString(json)
            for s in self.monSubscribers() { s.conn.send(text) }
        }
    }

    func monSubscribe(_ s: Session, on: Bool) {
        s.monSubscribed = on
        // 已经在采：新来的先拿最近一条，不用等
        if on, let l = monitor.last, monoSec() - l.at < 2 { s.conn.sendJSON(l.json) }
        refreshMonitor()
    }

    /// 订阅数变化后调（订阅、退订、断开）
    func refreshMonitor() { monitor.setActive(!monSubscribers().isEmpty) }

    func monitorStatusJSON() -> JSONObject {
        ["ok": true, "active": monitor.active, "subscribers": monSubscribers().count, "reads": monitor.reads]
    }
}
