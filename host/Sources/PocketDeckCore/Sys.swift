import Foundation
import IOKit.ps
import Darwin

/// §10 系统读数。
public struct SysMonitor {
    var prevTicks: [(user: UInt64, sys: UInt64, idle: UInt64, nice: UInt64)] = []

    public init() {}

    /// CPU 占用（0–1），基于 host_processor_info 两次采样的差值；首次调用返回 nil。
    public mutating func cpu() -> Double? {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return nil }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)) }
        var cur: [(UInt64, UInt64, UInt64, UInt64)] = []
        for i in 0..<Int(count) {
            let b = Int(CPU_STATE_MAX) * i
            cur.append((UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_USER)])),
                        UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_SYSTEM)])),
                        UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_IDLE)])),
                        UInt64(UInt32(bitPattern: info[b + Int(CPU_STATE_NICE)]))))
        }
        defer { prevTicks = cur.map { (user: $0.0, sys: $0.1, idle: $0.2, nice: $0.3) } }
        guard prevTicks.count == cur.count else { return nil }
        var busy: UInt64 = 0, total: UInt64 = 0
        for (p, c) in zip(prevTicks, cur) {
            let du = c.0 &- p.user, ds = c.1 &- p.sys, di = c.2 &- p.idle, dn = c.3 &- p.nice
            busy += du + ds + dn; total += du + ds + dn + di
        }
        guard total > 0 else { return nil }
        return (Double(busy) / Double(total) * 1000).rounded() / 1000
    }

    /// (已用, 总量) 字节。已用 = active + wired + compressed（与活动监视器的「已使用内存」口径接近）。
    public func memory() -> (used: Double, total: Double)? {
        var stats = vm_statistics64()
        var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &n) }
        }
        guard kr == KERN_SUCCESS else { return nil }
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let ps = Double(pageSize)
        let used = (Double(stats.active_count) + Double(stats.wire_count) + Double(stats.compressor_page_count)) * ps
        return (used, Double(ProcessInfo.processInfo.physicalMemory))
    }

    /// 电池；台式机或读不到返回 nil。
    public func battery() -> (pct: Int, charging: Bool)? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            let charging = (d[kIOPSIsChargingKey] as? Bool) ?? false
            return (Int((Double(cur) / Double(max) * 100).rounded()), charging)
        }
        return nil
    }

    public mutating func snapshot() -> JSONObject {
        var o: JSONObject = ["type": "sys", "temp": NSNull(), "ts": nowMs()]
        o["cpu"] = cpu() ?? NSNull()
        if let m = memory() { o["mem_used"] = m.used; o["mem_total"] = m.total } else { o["mem_used"] = NSNull(); o["mem_total"] = NSNull() }
        if let b = battery() { o["battery"] = ["pct": b.pct, "charging": b.charging] } else { o["battery"] = NSNull() }
        return o
    }
}
