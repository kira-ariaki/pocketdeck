import Darwin
import Foundation

/// 性能档（§17）：安静、平衡、性能。写内核 `kern.thor_perf_mode`，只管 CPU、GPU 频率和风扇，与低电量模式无关。
/// 内核不跨重启保存，选择存在 settings.json 的 `perf_mode`，接口出现时写回去。没有这个接口的机器上什么都不做。
final class PerfLink {
    static let names = ["balanced", "quiet", "performance"]     // 下标就是内核的值
    var mode: String?
    // 两处可替换：测试不碰内核
    var read: () -> Int32? = {
        var v: Int32 = 0, n = MemoryLayout<Int32>.size
        return sysctlbyname("kern.thor_perf_mode", &v, &n, nil, 0) == 0 ? v : nil
    }
    var write: (Int32) -> Bool = { v in
        var v = v
        return sysctlbyname("kern.thor_perf_mode", nil, nil, &v, MemoryLayout<Int32>.size) == 0
    }
    var current: String? { read().flatMap { Self.names.indices.contains(Int($0)) ? Self.names[Int($0)] : nil } }
}

extension PDHost {
    // MARK: 都在 pdQueue 上

    /// 定时调：第一次看到接口时恢复存的档位，之后只跟着内核的值走
    func perfLook() {
        guard let now = perf.current else { return }
        if perf.mode == nil, let saved = settings.extra["perf_mode"] as? String, saved != now,
           let v = PerfLink.names.firstIndex(of: saved) {
            let ok = perf.write(Int32(v))
            log("perf: restore \(saved) \(ok ? "ok" : "failed")")
        }
        let m = perf.current ?? now
        guard m != perf.mode else { return }
        perf.mode = m
        sendPerf()
    }
    func perfJSON(failed: Bool = false) -> JSONObject { ["type": "perf", "mode": perf.mode ?? NSNull(), "failed": failed] }
    private func sendPerf(failed: Bool = false) { for s in localShells() { s.conn.sendJSON(perfJSON(failed: failed)) } }

    func perfSet(_ name: String) -> Bool {
        guard perf.current != nil, let v = PerfLink.names.firstIndex(of: name) else { return false }
        let ok = perf.write(Int32(v)) && perf.current == name
        if ok { settings.extra["perf_mode"] = name; settings.save() }
        perf.mode = perf.current
        log("perf: \(name) \(ok ? "ok" : "failed")")
        sendPerf(failed: !ok)
        return ok
    }
    func handlePerfSet(_ s: Session, _ o: JSONObject) throws {
        let seq = try checkSeq(o)
        guard let m = o["mode"] as? String, PerfLink.names.contains(m) else { throw FieldError(field: "mode") }
        guard s.scopes.contains("system") else { s.error("forbidden", "no system permission", refSeq: seq); return }
        if !perfSet(m), perf.mode == nil { s.conn.sendJSON(perfJSON(failed: true)) }
    }
}
