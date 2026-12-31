import Foundation

extension PDHost {
    // MARK: 动作（§6）

    func handleAction(_ s: Session, _ o: JSONObject) throws {
        _ = try checkSeq(o)
        guard let rid = o["request_id"] as? String, !rid.isEmpty else { throw FieldError(field: "request_id") }
        guard let dev = s.deviceId else { return }
        let now = monoSec()
        if var prev = dedup.lookup(device: dev, rid: rid, now: now) {
            prev["dedup"] = true
            s.conn.sendJSON(prev)
            return
        }
        let err = runAction(s, dev, o["action"], allowRef: true)
        // 只记种类和系统动作名，不记按键、应用和文字
        let act = o["action"] as? JSONObject
        let op = (act?["op"] as? String).flatMap { systemOps.contains($0) ? $0 : nil }
        log("action: \((act?["type"] as? String).map { String($0.prefix(12)) } ?? "?") \(op ?? "") \(err ?? "ok")")
        var res: JSONObject = ["type": "action.result", "request_id": rid, "ok": err == nil]
        if let err { res["error"] = err }
        dedup.store(device: dev, rid: rid, result: res, now: now)
        s.conn.sendJSON(res)
    }

    /// 返回错误码，nil 表示成功。
    func runAction(_ s: Session, _ dev: String, _ raw: Any?, allowRef: Bool) -> String? {
        guard let a = raw as? JSONObject, let t = a["type"] as? String else { return "bad_action" }
        if t == "ref" {
            guard allowRef, let id = a["id"] as? String else { return "bad_action" }
            guard let item = currentPanel?.item(id) else { return "unknown_ref" }
            return runAction(s, dev, item.action, allowRef: false)
        }
        guard let km = keymap else { return "bad_action" }
        if let e = PanelValidator.checkAction(a, keymap: km) {
            _ = e
            return "bad_action"
        }
        let need: String
        switch t {
        case "shortcut": need = "shortcut"
        case "launch", "activate": need = "launch"
        case "system": need = "system"
        default: return "bad_action"
        }
        guard s.scopes.contains(need) else { return "forbidden" }
        switch t {
        case "shortcut":
            let (code, mods) = km.resolveShortcut(a["keys"] as! [String])!
            record(dev, "key", ["code": code, "down": true, "mods": mods, "rep": false])
            record(dev, "key", ["code": code, "down": false, "mods": mods, "rep": false])
            if injectorMode == "post" { postShortcut(code: code, mods: mods, km: km) }
        case "launch":
            let b = a["bundle_id"] as! String
            record(dev, "launch", ["bundle_id": b])
            if let e = injector.launch(bundleId: b) { return e }
        case "activate":
            let pid = jsonInt(a["pid"])
            let b = pid == nil ? a["bundle_id"] as? String : nil
            record(dev, "activate", pid != nil ? ["pid": pid!] : ["bundle_id": b!])
            if let e = injector.activate(bundleId: b, pid: pid) { return e }
        case "system":
            let op = a["op"] as! String
            record(dev, "system", ["op": op])
            if let e = injector.system(op) { return e }
        default: return "bad_action"
        }
        return nil
    }

    /// §13 `volume.set`：拖滑块时连着发，不走 action（不回结果、不去重）
    func handleVolumeSet(_ s: Session, _ o: JSONObject) throws {
        let seq = try checkSeq(o)
        let level = min(max(try reqNumber(o, "level"), 0), 1)
        guard let dev = s.deviceId else { return }
        guard s.scopes.contains("system") else { s.error("forbidden", "no system permission", refSeq: seq); return }
        record(dev, "volume", ["level": level])
        injector.setVolume(level)
    }

    /// 修饰键按下 → 主键按下/抬起 → 修饰键抬起。事件记录只记主键两条（§11.1）。
    func postShortcut(code: Int, mods: [String], km: Keymap) {
        var held = [String]()
        for m in mods {
            held.append(m)
            injector.key(code: km.modifiers[m]!, down: true, mods: held, rep: false)
        }
        injector.key(code: code, down: true, mods: mods, rep: false)
        injector.key(code: code, down: false, mods: mods, rep: false)
        for m in mods.reversed() {
            held.removeAll { $0 == m }
            injector.key(code: km.modifiers[m]!, down: false, mods: held, rep: false)
        }
    }
}
