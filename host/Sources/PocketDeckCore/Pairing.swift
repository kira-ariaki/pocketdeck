import Foundation

public struct PairCode {
    public let code: String
    public let expiresMono: Double
    public let expiresMs: Int64
}

public final class PendingPair {
    public let session: Session
    public let name: String
    public let scopes: [String]
    public let createdMs: Int64
    var timer: DispatchWorkItem?
    init(session: Session, name: String, scopes: [String]) {
        self.session = session; self.name = name; self.scopes = scopes; self.createdMs = nowMs()
    }
}

extension PDHost {
    // MARK: 配对码（§4.1–4.2）

    /// 生成新配对码（作废旧码），返回配对链接与过期时间。
    @discardableResult
    public func newPairCode() -> (url: String, appURL: String, expires: Int64) {
        let code = base32Lower(randomBytes(16))
        let pc = PairCode(code: code, expiresMono: monoSec() + config.pairCodeSec,
                          expiresMs: nowMs() + Int64(config.pairCodeSec * 1000))
        pairCode = pc
        log("pair: new pairing code issued (valid \(Int(config.pairCodeSec))s)")
        notify(.pairCodeChanged)
        return (pairURL(pc.code), appPairURL(pc.code), pc.expiresMs)
    }

    func pairURL(_ code: String) -> String { publicBaseURL() + "/#pair=" + code }

    /// App 链接（§4）：`pocketdeck://pair?h=<host:port>&c=<码>&fp=<根证书指纹>`
    func appPairURL(_ code: String) -> String {
        var u = "pocketdeck://pair?h=\(publicHost()):\(config.port)&c=\(code)"
        if let fp = tls?.caFingerprint { u += "&fp=" + fp }
        return u
    }

    /// 当前有效的 App 配对链接（给配对窗口的二维码）。
    public func currentAppPairLink() -> (url: String, expiresMono: Double)? {
        guard let pc = pairCode, monoSec() < pc.expiresMono else { return nil }
        return (appPairURL(pc.code), pc.expiresMono)
    }

    /// 当前有效的配对链接（给配对窗口）。
    public func currentPairLink() -> (url: String, expiresMono: Double)? {
        guard let pc = pairCode, monoSec() < pc.expiresMono else { return nil }
        return (pairURL(pc.code), pc.expiresMono)
    }

    public func cancelPairCode() { pairCode = nil }

    /// 校验并立即作废（不论结果）。
    func consumePairCode(_ code: String) -> Bool {
        guard let pc = pairCode else { return false }
        let ok = constantTimeEqual(Array(code.utf8), Array(pc.code.utf8)) && monoSec() < pc.expiresMono
        if ok { pairCode = nil; notify(.pairCodeChanged) }
        return ok
    }

    // MARK: hello（§3）

    func handleHello(_ s: Session, _ o: JSONObject) throws {
        let ip = s.conn.remoteIP
        // 字段类型
        guard o["proto"] != nil, let proto = jsonInt(o["proto"]) else { throw FieldError(field: "proto") }
        let client = o["client"]
        if client != nil && !(client is NSNull) && !(client is JSONObject) { throw FieldError(field: "client") }
        let token = try optString(o, "token")
        let deviceId = try optString(o, "device_id")
        let pairCodeIn = try optString(o, "pair_code")
        var name = ((client as? JSONObject)?["name"] as? String) ?? ""
        name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        if name.isEmpty { name = "Unnamed device" }

        if authFails.isBlocked(ip, now: monoSec()) {
            log("ws conn \(s.conn.id) from \(ip): hello refused, too many auth failures")
            terminate(s, code: 4003, error: ("rate_limited", "too many failed attempts, try again later"), reason: "auth rate limited")
            return
        }
        guard proto == 1 else {
            terminate(s, code: 4001, error: ("proto_unsupported", "unsupported protocol version"), reason: "proto \(proto)",
                      extra: ["supported": [1]])
            return
        }
        if let token {
            guard let rec = devices.verify(deviceId: deviceId, token: token) else {
                authFails.recordFailure(ip, now: monoSec())
                log("ws conn \(s.conn.id) from \(ip): auth failed")
                terminate(s, code: 4003, error: ("auth_failed", "device not paired or token invalid"), reason: "auth failed")
                return
            }
            log("ws conn \(s.conn.id) from \(ip): authenticated as \(rec.deviceId) (\(rec.name))")
            becomeAuthed(s, rec)
            return
        }
        if let code = pairCodeIn {
            guard consumePairCode(code) else {
                authFails.recordFailure(ip, now: monoSec())
                log("ws conn \(s.conn.id) from \(ip): pairing code invalid")
                terminate(s, code: 4003, error: ("pair_code_invalid", "pairing code invalid or expired"), reason: "pair code invalid")
                return
            }
            startPending(s, name: name)
            return
        }
        terminate(s, code: 4003, error: ("need_pair", "pair first"), reason: "need pair")
    }

    func optString(_ o: JSONObject, _ k: String) throws -> String? {
        guard let v = o[k], !(v is NSNull) else { return nil }
        guard let str = v as? String else { throw FieldError(field: k) }
        return str
    }

    func startPending(_ s: Session, name: String) {
        s.state = .pairPending
        s.deviceName = name
        let p = PendingPair(session: s, name: name, scopes: defaultScopes)
        let t = DispatchWorkItem { [weak self, weak p] in
            guard let self, let p, self.pending.contains(where: { $0 === p }) else { return }
            self.pending.removeAll { $0 === p }
            log("pair: confirmation for \"\(p.name)\" timed out")
            self.notify(.pairResolved)
            self.terminate(p.session, code: 4008, error: ("pair_timeout", "not confirmed on the Mac in time"), reason: "pair timeout")
        }
        p.timer = t
        pending.append(p)
        pdQueue.asyncAfter(deadline: .now() + config.pairConfirmSec, execute: t)
        s.conn.sendJSON(["type": "pair.pending"])
        log("pair: ws conn \(s.conn.id) from \(s.conn.remoteIP) waiting for confirmation (\"\(name)\")")
        notify(.pairPending)
    }

    /// 处理最早的待确认配对。返回是否有可处理的请求。
    @discardableResult
    public func resolvePending(approve: Bool, which: PendingPair? = nil) -> JSONObject? {
        guard let p = which ?? pending.first, let i = pending.firstIndex(where: { $0 === p }) else { return nil }
        pending.remove(at: i)
        p.timer?.cancel()
        notify(.pairResolved)
        let s = p.session
        guard approve else {
            log("pair: \"\(p.name)\" denied")
            terminate(s, code: 4003, error: ("pair_denied", "pairing denied on the Mac"), reason: "pair denied")
            return ["device_id": NSNull()]
        }
        let (rec, token) = issueDevice(name: p.name, scopes: p.scopes, local: false)
        let id = rec.deviceId
        log("pair: \"\(p.name)\" approved as \(id), scopes=\(p.scopes.joined(separator: ","))")
        notify(.devicesChanged)
        s.conn.sendJSON(["type": "pair.ok", "device_id": id, "token": token, "scopes": p.scopes])
        becomeAuthed(s, rec)
        return ["device_id": id]
    }

    /// 建一条设备记录并存盘。令牌明文只在返回值里，库里只有哈希。
    private func issueDevice(name: String, scopes: [String], local: Bool) -> (DeviceRecord, String) {
        var id = ""
        repeat { id = "d_" + randomAlnum(12) } while devices.find(id) != nil
        let token = base64url(randomBytes(32))
        let t = nowMs()
        var rec = DeviceRecord(deviceId: id, name: name, tokenSHA256: sha256Hex(token), scopes: scopes, created: t, lastSeen: t)
        rec.local = local
        devices.add(rec)
        return (rec, token)
    }

    /// `pair.local`（§11）：给本机壳直接发一份凭据。控制口只认同一用户，不再弹确认。
    /// 只撤销上一条带「本机壳」标记的记录；别的设备（哪怕同名）和待确认的配对都不动。
    func pairLocal(name: String) -> JSONObject {
        for old in devices.devices where old.local { revoke(old.deviceId) }
        let (rec, token) = issueDevice(name: name, scopes: defaultScopes, local: true)
        log("pair: local shell \"\(name)\" issued as \(rec.deviceId)")
        notify(.devicesChanged)
        return ["ok": true, "host": "127.0.0.1:\(config.port)", "fp": tls?.caFingerprint ?? NSNull(),
                "device_id": rec.deviceId, "token": token]
    }

    func becomeAuthed(_ s: Session, _ rec: DeviceRecord) {
        s.state = .authed
        s.deviceId = rec.deviceId
        s.deviceName = rec.name
        s.scopes = Set(rec.scopes)
        devices.touch(rec.deviceId, at: nowMs())
        s.conn.sendJSON(["type": "welcome", "device_id": rec.deviceId, "scopes": rec.scopes,
                         "host": ["name": NetInfo.computerName(), "os": NetInfo.osVersionString(),
                                  "version": pocketDeckVersion, "ax": axTrusted, "lan": lan],
                         "lease": leaseJSON(for: rec.deviceId)])
        sendSnapshot(s)
        if rec.local, pad.present { s.conn.sendJSON(padJSON()) }
        if rec.local, perf.mode != nil { s.conn.sendJSON(perfJSON()) }
        notify(.statusChanged)
    }

    // MARK: 撤销（§4）

    /// 这台设备现在有没有已鉴权的连接（菜单里显示「在线」用）
    public func isOnline(_ deviceId: String) -> Bool {
        authedSessions().contains { $0.deviceId == deviceId }
    }

    @discardableResult
    public func revoke(_ deviceId: String) -> Bool {
        guard devices.remove(deviceId) else { return false }
        log("devices: \(deviceId) revoked")
        for s in authedSessions() where s.deviceId == deviceId {
            terminate(s, code: 4003, error: ("revoked", "this device was revoked"), reason: "revoked")
        }
        dedup.forget(device: deviceId)
        releaseDevice(deviceId, reason: "revoked")
        notify(.devicesChanged)
        return true
    }
}
