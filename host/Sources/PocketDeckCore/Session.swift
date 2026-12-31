import Foundation

public enum SessionState { case awaitingHello, pairPending, authed, closed }

/// 每条 WebSocket 连接的会话状态。
public final class Session {
    public let conn: WSConn
    public var state: SessionState = .awaitingHello
    public var helloTimer: DispatchWorkItem?
    public var deviceId: String?
    public var deviceName: String = ""
    public var scopes: Set<String> = []
    var limiter = SlidingWindowLimiter(limit: 600, window: 1.0)
    var rateErr = Throttle(interval: 2.0)
    var leaseErr = Throttle(interval: 2.0)
    public var sysSubscribed = false
    /// §13 硬件监视
    public var monSubscribed = false
    /// §14 键盘状态；kbdFocus：还要知道焦点在不在文字框
    public var kbdSubscribed = false, kbdFocus = false
    /// §12 Touch Bar 订阅与最后一次点按（断开、release_all 时补 down:false 用）
    public var tbSubscribed = false
    var tbLast: (x: Double, y: Double, down: Bool)?
    var ended = false
    public init(conn: WSConn) { self.conn = conn }

    func error(_ code: String, _ message: String, refSeq: Any? = nil, extra: JSONObject = [:]) {
        var o: JSONObject = ["type": "error", "code": code, "message": message]
        if let r = refSeq { o["ref_seq"] = r }
        for (k, v) in extra { o[k] = v }
        conn.sendJSON(o)
    }
}

public enum HostEvent { case statusChanged, pairPending, pairResolved, devicesChanged, pairCodeChanged }

public let defaultScopes = ["input", "shortcut", "launch", "system"]

/// 消息字段类型错（→ 4000）。
struct FieldError: Error { let field: String }

extension PDHost {
    func session(_ c: WSConn) -> Session? { c.userInfo as? Session }

    func authedSessions() -> [Session] { sessions.values.filter { $0.state == .authed }.sorted { $0.conn.id < $1.conn.id } }

    func sessionOpened(_ c: WSConn) {
        let s = Session(conn: c)
        c.userInfo = s
        sessions[c.id] = s
        log("ws conn \(c.id) from \(c.remoteIP): opened")
        let t = DispatchWorkItem { [weak self, weak s] in
            guard let self, let s, s.state == .awaitingHello else { return }
            log("ws conn \(c.id): no hello within 5s")
            self.terminate(s, code: 4000, error: ("hello_timeout", "the first message must be hello"), reason: "hello timeout")
        }
        s.helloTimer = t
        pdQueue.asyncAfter(deadline: .now() + 5, execute: t)
    }

    /// 发 error（可选）后以 code 关闭，并立即做断开清理。
    func terminate(_ s: Session, code: UInt16, error: (String, String)?, reason: String, extra: JSONObject = [:]) {
        if let (c, m) = error { s.error(c, m, extra: extra) }
        endSession(s, reason: reason)
        s.conn.close(code: code)
    }

    func sessionText(_ c: WSConn, _ text: String) {
        guard let s = session(c), s.state != .closed else { return }
        let now = monoSec()
        if s.state != .awaitingHello {
            // §1 每连接任意 1000 ms 滑动窗口最多 600 条，超出丢弃，每 2 秒最多回一次 rate_limited
            if !s.limiter.allow(now: now) {
                if s.rateErr.fire(now: now) { s.error("rate_limited", "too many messages") }
                return
            }
        }
        guard let o = parseJSONObject(text), let type = o["type"] as? String else {
            terminate(s, code: 4000, error: ("protocol", "a message must be a JSON object with type"), reason: "bad message")
            return
        }
        do {
            switch s.state {
            case .awaitingHello:
                s.helloTimer?.cancel()
                guard type == "hello" else {
                    terminate(s, code: 4000, error: ("protocol", "the first message must be hello"), reason: "first message not hello")
                    return
                }
                try handleHello(s, o)
            case .pairPending:
                if type == "ping" { pong(s, o) }
            case .authed:
                try dispatch(s, type, o)
            case .closed: break
            }
        } catch let e as FieldError {
            terminate(s, code: 4000, error: ("protocol", "wrong field type: \(e.field)"), reason: "field type error \(e.field)")
        } catch {
            terminate(s, code: 4000, error: ("protocol", "malformed message"), reason: "\(error)")
        }
    }

    func pong(_ s: Session, _ o: JSONObject) {
        s.conn.sendJSON(["type": "pong", "ts": o["ts"] ?? NSNull(), "host_ts": nowMs()])
    }

    func sessionClosed(_ c: WSConn) {
        guard let s = session(c) else { return }
        endSession(s, reason: "connection closed")
        sessions[c.id] = nil
    }

    func sessionViolation(_ c: WSConn, code: UInt16) {
        if let s = session(c) { endSession(s, reason: "websocket violation \(code)") }
    }

    /// 断开清理：撤掉待确认配对、释放按键与租约。幂等。
    func endSession(_ s: Session, reason: String) {
        guard !s.ended else { return }
        s.ended = true
        let wasAuthed = s.state == .authed
        s.state = .closed
        s.helloTimer?.cancel()
        if let i = pending.firstIndex(where: { $0.session === s }) {
            pending[i].timer?.cancel()
            pending.remove(at: i)
            log("pair: pending request from ws conn \(s.conn.id) dropped (\(reason))")
            notify(.pairResolved)
        }
        if wasAuthed, let d = s.deviceId {
            log("ws conn \(s.conn.id) device \(d): disconnected (\(reason))")
            touchBarRelease(s, reason: "disconnect")
            touchBarSessionEnded(s)
            deviceDisconnected(d, session: s)
            refreshMonitor()
            refreshKeyboardWatch()
        } else {
            log("ws conn \(s.conn.id): closed (\(reason))")
        }
        notify(.statusChanged)
    }
}
