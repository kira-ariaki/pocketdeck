// 本机壳（Thor 下屏）领凭据：连 Host 的控制口（protocol.md §11），发 `pair.local`，拿到的凭据只放内存。
import Foundation

/// `pair.local` 的回复
public struct LocalCredential: Equatable, Sendable {
    public let host: String
    public let fp: String?
    public let deviceID: String
    public let token: String

    public init(host: String, fp: String?, deviceID: String, token: String) {
        self.host = host; self.fp = fp; self.deviceID = deviceID; self.token = token
    }

    /// 控制口回的一行 JSON。`ok` 不是 true、缺字段、host 不合法都返回 nil。
    public init?(reply line: String) {
        guard let o = WireCodec.decode(line), WireCodec.bool(o["ok"]) == true,
              let h = o["host"] as? String, PairLink.validHostPort(h),
              let d = o["device_id"] as? String, !d.isEmpty,
              let t = o["token"] as? String, !t.isEmpty else { return nil }
        self.init(host: h, fp: o["fp"] as? String, deviceID: d, token: t)
    }

    var stored: Credentials { Credentials(host: host, fp: fp, deviceID: deviceID, token: token, hostName: nil) }
}

/// 没连上时每 2 秒去领一次凭据：Host 还没起来、凭据被撤销、Host 重启、数据目录换了（证书也换了）都走这一条。
/// 领到之后给连接 `grace` 秒，免得刚发起的连接被下一次领取作废。
@MainActor
public final class LocalLinker {
    public static let retryEvery = 2.0
    static let grace = 6.0

    private let store: DeckStore
    private let scheduler: Scheduler
    private let now: () -> Double
    private let claim: @MainActor () async -> LocalCredential?
    private var timer: Cancellable?
    private var claimedAt: Double?
    private var claiming = false

    /// socket：Host 的 control.sock；name：设备列表里显示的名字
    public convenience init(store: DeckStore, socket: String, name: String) {
        self.init(store: store, scheduler: MainQueueScheduler(), now: { ProcessInfo.processInfo.systemUptime }) {
            await Task.detached { ControlSocket.pairLocal(path: socket, name: name) }.value
        }
    }

    init(store: DeckStore, scheduler: Scheduler, now: @escaping () -> Double,
         claim: @escaping @MainActor () async -> LocalCredential?) {
        self.store = store; self.scheduler = scheduler; self.now = now; self.claim = claim
    }

    public func start() { guard timer == nil else { return }; loop() }
    public func stop() { timer?.cancel(); timer = nil }

    private func loop() {
        timer = scheduler.after(Self.retryEvery) { [weak self] in self?.loop() }
        Task { await step() }
    }

    /// 要不要现在去领：连着、正在领、刚领完还在连，都不领。被撤销或鉴权失败不等 grace。
    var due: Bool {
        if claiming { return false }
        switch store.conn {
        case .connected: return false
        case .failed, .unpaired: return true
        default: return claimedAt.map { now() - $0 >= Self.grace } ?? true
        }
    }

    func step() async {
        guard due else { return }
        claiming = true
        let c = await claim()
        claiming = false
        // 等回复的这段时间里旧连接可能自己好了；但 Host 已经发了新凭据、作废了旧的，仍然要换
        guard timer != nil, let c else { return }
        claimedAt = now()
        store.adopt(c)
    }
}

/// 壳发给 Host 控制口的其他命令（`pointer.exclude`、`ax.request`）。不等结果，失败就算了：重连后会再发。
public enum LocalControl {
    public static func send(_ o: [String: Any], socket: String) {
        guard let req = WireCodec.encode(o) else { return }
        Task.detached { _ = ControlSocket.request(path: socket, line: req) }
    }
}

/// 控制口客户端：一行请求、一行回复。阻塞调用，别放主线程。
enum ControlSocket {
    static func pairLocal(path: String, name: String) -> LocalCredential? {
        guard let req = WireCodec.encode(["cmd": "pair.local", "name": name]),
              let line = request(path: path, line: req) else { return nil }
        return LocalCredential(reply: line)
    }

    static func request(path: String, line: String, timeout: Int = 3) -> String? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var tv = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard rc == 0 else { return nil }
        let out = Array((line + "\n").utf8)
        var off = 0
        while off < out.count {
            let n = out[off...].withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
            guard n > 0 else { return nil }
            off += n
        }
        var buf = [UInt8](), chunk = [UInt8](repeating: 0, count: 4096)
        while buf.count < 1 << 16 {
            let n = read(fd, &chunk, chunk.count)
            guard n > 0 else { return nil }
            buf.append(contentsOf: chunk[0..<n])
            if let nl = buf.firstIndex(of: 0x0A) { return String(decoding: buf[..<nl], as: UTF8.self) }
        }
        return nil
    }
}
