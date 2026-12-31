// 硬件监视的读数（protocol.md §13）。每个值都可以没有：nil = 没有来源，界面隐藏或列进「暂无数据源」，不画成 0。
import Foundation

public struct MonReading: Equatable, Sendable {
    public struct Core: Equatable, Sendable, Identifiable { public var id: Int; public var cluster: Int?; public var load: Double?; public var reserved: Bool }
    public struct Clock: Equatable, Sendable { public var mhz: Double?; public var voteMHz: Double? }
    public struct Memory: Equatable, Sendable { public var total: Double; public var used: Double; public var compressed: Double?; public var swap: Double? }
    public struct Net: Equatable, Sendable { public var rx: Double; public var tx: Double; public var interfaces: [String] }
    public struct Temp: Equatable, Sendable, Identifiable { public var id: String; public var celsius: Double }
    public struct Fan: Equatable, Sendable { public var rpm: Double?; public var duty: Double?; public var neverStarted: Bool }
    /// 有来源但画面静止时 still = true，数字全是 nil
    public struct Pace: Equatable, Sendable {
        public var hz: Double?; public var still: Bool
        public var fps: Double?; public var p50: Double?; public var p90: Double?; public var max: Double?; public var windowS: Double?
    }
    public struct Battery: Equatable, Sendable {
        public var pct: Double; public var charging: Bool?; public var external: Bool?
        public var mV: Double?; public var mA: Double?; public var temp: Double?
    }
    public struct Power: Equatable, Sendable { public var watts: Double; public var basis: String? }
    public struct Volume: Equatable, Sendable { public var level: Double; public var muted: Bool? }

    public var thor = false
    /// 内核有遥测，但版本不认
    public var refused = false
    public var cpu: Double?
    public var cores: [Core] = []
    public var clocks: [Clock]?
    public var memory: Memory?
    public var net: Net?
    public var thermal: Int?
    public var throttle: Int?
    public var temps: [Temp] = []
    /// 估计值
    public var gpuBusy: Double?
    /// 请求的频率，不是实测
    public var gpuMHz: Double?
    public var fan: Fan?
    public var top: Pace?
    public var bottom: Pace?
    public var battery: Battery?
    public var power: Power?
    public var volume: Volume?
    public var pending: [String] = []
    public var missing: [String] = []
    public init() {}

    public var hottest: Temp? { temps.max { $0.celsius < $1.celsius } }
}

extension WireCodec {
    static func mon(_ o: JSON) -> MonReading {
        var r = MonReading()
        r.thor = o["platform"] as? String == "thor"
        r.refused = o["telemetry"] as? String == "refused"
        r.cpu = num(o["cpu"])
        r.cores = (o["cores"] as? [Any] ?? []).compactMap { v in
            guard let c = v as? JSON, let id = int(c["id"]) else { return nil }
            return .init(id: id, cluster: int(c["cluster"]), load: num(c["load"]), reserved: bool(c["reserved"]) ?? false)
        }
        r.clocks = (o["clocks"] as? [Any])?.map { v in
            let c = v as? JSON
            return .init(mhz: num(c?["mhz"]), voteMHz: num(c?["vote_mhz"]))
        }
        if let m = o["mem"] as? JSON, let t = num(m["total"]), t > 0, let u = num(m["used"]) {
            r.memory = .init(total: t, used: u, compressed: num(m["compressed"]), swap: num(m["swap"]))
        }
        if let n = o["net"] as? JSON, let rx = num(n["rx"]), let tx = num(n["tx"]) {
            r.net = .init(rx: rx, tx: tx, interfaces: n["ifs"] as? [String] ?? [])
        }
        r.thermal = int(o["thermal"])
        r.throttle = int(o["throttle"])
        r.temps = (o["temps"] as? [Any] ?? []).compactMap { v in
            guard let t = v as? JSON, let id = t["id"] as? String, let c = num(t["c"]) else { return nil }
            return .init(id: id, celsius: c)
        }
        let g = o["gpu"] as? JSON
        r.gpuBusy = num(g?["busy_est"]); r.gpuMHz = num(g?["vote_mhz"])
        if let f = o["fan"] as? JSON { r.fan = .init(rpm: num(f["rpm"]), duty: num(f["duty"]), neverStarted: bool(f["never_started"]) ?? false) }
        func pace(_ k: String) -> MonReading.Pace? {
            guard let p = (o["pace"] as? JSON)?[k] as? JSON else { return nil }
            return .init(hz: num(p["hz"]), still: bool(p["still"]) ?? false, fps: num(p["fps"]), p50: num(p["p50"]), p90: num(p["p90"]),
                         max: num(p["max"]), windowS: num(p["window_s"]))
        }
        r.top = pace("top"); r.bottom = pace("bottom")
        if let b = o["battery"] as? JSON, let pct = num(b["pct"]) {
            r.battery = .init(pct: pct, charging: bool(b["charging"]), external: bool(b["external"]), mV: num(b["mv"]), mA: num(b["ma"]), temp: num(b["temp"]))
        }
        if let p = o["power"] as? JSON, let w = num(p["est_w"]) { r.power = .init(watts: w, basis: p["basis"] as? String) }
        if let v = o["volume"] as? JSON, let l = num(v["level"]) { r.volume = .init(level: min(max(l, 0), 1), muted: bool(v["muted"])) }
        r.pending = o["pending"] as? [String] ?? []
        r.missing = o["missing"] as? [String] ?? []
        return r
    }
}

extension DeckStore {
    /// 图上留多少条（每秒一条）
    public static let monHistoryMax = 60

    func acceptMon(_ r: MonReading) {
        mon = r
        monHistory.append(r)
        if monHistory.count > Self.monHistoryMax { monHistory.removeFirst(monHistory.count - Self.monHistoryMax) }
    }
    func clearMon() { mon = nil; monHistory = [] }
}

// MARK: - 演示数据

extension MonReading {
    /// 编的数，只给截图和预览用。telemetry = false：Thor 上只有公开接口的样子
    static func demo(_ n: Int, telemetry: Bool = true) -> MonReading {
        func wave(_ base: Double, _ amp: Double, _ period: Double, _ phase: Double = 0) -> Double { base + amp * sin(Double(n) / period + phase) }
        var r = MonReading()
        r.thor = true
        let base: [Double] = [0.46, 0.46, 0.46, 0.33, 0.33, 0.33, 0, 0.62]
        let cluster = [0, 0, 0, 1, 1, 1, 1, 2]
        for c in 0...7 {
            let phase = Double(c)
            let v: Double = wave(base[c], 0.18, 5 + phase, phase)
            r.cores.append(Core(id: c, cluster: cluster[c], load: c == 6 ? nil : min(max(v, 0.02), 1), reserved: c == 6))
        }
        let l = r.cores.compactMap(\.load)
        r.cpu = l.reduce(0, +) / Double(l.count)
        r.memory = .init(total: 16 * 1_073_741_824, used: wave(7.4, 0.3, 9) * 1_073_741_824, compressed: 0.9 * 1_073_741_824, swap: 0)
        r.net = .init(rx: wave(2.1, 1.7, 4) * 1_048_576, tx: wave(0.4, 0.25, 6, 1) * 1_048_576, interfaces: ["en0"])
        r.thermal = 1
        r.volume = .init(level: 0.45, muted: false)
        guard telemetry else {
            r.missing = ["temps", "fan", "throttle", "cpu_clock", "gpu_busy", "gpu_clock", "pace_top", "pace_bottom", "battery", "power"]
            return r
        }
        r.clocks = [.init(mhz: 1555, voteMHz: 1555), .init(mhz: 1920, voteMHz: 2227), .init(mhz: 2476, voteMHz: 2956)]
        r.throttle = 1
        r.temps = [("cpu0-2", 66.1), ("cpu3-6", 74.8), ("cpu7", 79.3), ("cpuss", 71.2), ("gpu", 68.4), ("modem", 52.7)].map { .init(id: $0.0, celsius: $0.1) }
        r.gpuBusy = wave(0.41, 0.15, 7); r.gpuMHz = 475
        r.fan = .init(rpm: 4260, duty: 58.8, neverStarted: false)
        let hiccup = n % 9 == 4
        r.top = .init(hz: 60, still: false, fps: hiccup ? 58.5 : 59.9, p50: 16.7, p90: hiccup ? 17.4 : 16.9, max: hiccup ? 33.4 : 17.6, windowS: 2)
        let stall = n % 23 == 7
        r.bottom = .init(hz: 60, still: false, fps: stall ? 27.4 : 29.8, p50: 33.4, p90: stall ? 50.1 : 35, max: stall ? 116.7 : 50.1, windowS: 10)
        r.battery = .init(pct: 76, charging: false, external: false, mV: 3912, mA: -1610, temp: 31.3)
        r.power = .init(watts: 6.3, basis: "battery")
        return r
    }
}

extension DeckStore {
    /// 演示数据换成「没有内核遥测」的 Thor
    public func demoTelemetry(_ on: Bool) {
        guard isDemo else { return }
        clearMon()
        for n in 1...Self.monHistoryMax { acceptMon(.demo(n, telemetry: on)) }
    }
}
