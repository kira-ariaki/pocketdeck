import Foundation

/// §1 消息限流：任意 1000 ms 滑动窗口内最多 `limit` 条。只记被接受的消息，被丢弃的不进窗口。
public struct SlidingWindowLimiter {
    public let limit: Int
    public let window: Double
    private var times: [Double] = []
    private var head = 0

    public init(limit: Int = 600, window: Double = 1.0) { self.limit = limit; self.window = window }

    /// 返回 true 表示放行（并计数）。
    public mutating func allow(now: Double) -> Bool {
        while head < times.count && now - times[head] >= window { head += 1 }
        if head > 1024 && head * 2 > times.count { times.removeFirst(head); head = 0 }
        if times.count - head >= limit { return false }
        times.append(now)
        return true
    }

    public var inWindow: Int { times.count - head }
}

/// 每 `interval` 秒最多放行一次（错误回包节流用）。
public struct Throttle {
    public let interval: Double
    private var last: Double = -.infinity
    public init(interval: Double = 2.0) { self.interval = interval }
    public mutating func fire(now: Double) -> Bool {
        if now - last >= interval { last = now; return true }
        return false
    }
}

/// §4 同一来源 IP 60 秒内鉴权失败累计 `threshold` 次后封 `blockSec` 秒。
public struct AuthFailTracker {
    public let threshold: Int, windowSec: Double, blockSec: Double
    private var fails: [String: [Double]] = [:]
    private var blockedUntil: [String: Double] = [:]

    public init(threshold: Int = 10, windowSec: Double = 60, blockSec: Double = 60) {
        self.threshold = threshold; self.windowSec = windowSec; self.blockSec = blockSec
    }

    public func isBlocked(_ ip: String, now: Double) -> Bool {
        if let u = blockedUntil[ip], now < u { return true }
        return false
    }

    public mutating func recordFailure(_ ip: String, now: Double) {
        var l = (fails[ip] ?? []).filter { now - $0 < windowSec }
        l.append(now)
        if l.count >= threshold {
            blockedUntil[ip] = now + blockSec
            l.removeAll()
        }
        fails[ip] = l
        if fails.count > 4096 { prune(now: now) }
    }

    mutating func prune(now: Double) {
        fails = fails.filter { !$0.value.filter { now - $0 < windowSec }.isEmpty }
        blockedUntil = blockedUntil.filter { $0.value > now }
    }
}

/// §6 request_id 去重：同一设备 `ttl` 秒内重复的 request_id 返回上次结果。
public struct DedupCache {
    public let ttl: Double
    private var entries: [String: [String: (Double, JSONObject)]] = [:]   // device → rid → (时间, 结果)

    public init(ttl: Double = 60) { self.ttl = ttl }

    public mutating func lookup(device: String, rid: String, now: Double) -> JSONObject? {
        guard let e = entries[device]?[rid] else { return nil }
        if now - e.0 >= ttl { entries[device]?[rid] = nil; return nil }
        return e.1
    }

    public mutating func store(device: String, rid: String, result: JSONObject, now: Double) {
        var m = entries[device] ?? [:]
        if m.count > 512 { m = m.filter { now - $0.value.0 < ttl } }
        m[rid] = (now, result)
        entries[device] = m
    }

    public mutating func forget(device: String) { entries[device] = nil }
}
