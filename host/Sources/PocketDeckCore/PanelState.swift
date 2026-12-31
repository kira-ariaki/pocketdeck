import Foundation
import AppKit

extension PDHost {
    // MARK: 面板加载

    func loadKeymap() {
        do {
            keymap = try Keymap.load(config.keycodesFile)
            log("keycodes: loaded \(keymap!.keys.count) keys from \(config.keycodesFile.path)")
        } catch {
            log("keycodes: failed to load \(config.keycodesFile.path): \(error)")
        }
    }

    @discardableResult
    func reloadPanels() -> (loaded: [String], rejected: [JSONObject]) {
        guard let km = keymap else { return ([], [["file": "keycodes.json", "reason": "keycodes not loaded"]]) }
        panels = PanelLibrary.load(builtinDir: config.builtinPanelsDir, userDir: config.userPanelsDir, keymap: km)
        log("panels: loaded \(panels.loadedIds.joined(separator: ",")); rejected \(panels.rejected.count)")
        // 用当前上下文重新选面板并推送
        if !context.bundleId.isEmpty || currentPanel != nil {
            applyContext(force: true)
        } else {
            currentPanel = panels.select(bundleId: "")
        }
        return (panels.loadedIds, panels.rejected)
    }

    // MARK: 快照与增量（§8.1）

    func contextJSON() -> JSONObject { ["bundle_id": context.bundleId, "name": context.name] }

    func stripJSON() -> [JSONObject] { currentPanel?.stripJSON ?? [] }

    func deckJSON() -> JSONObject { currentPanel?.deckJSON ?? ["id": "none", "title": "", "cols": 1, "rows": 1, "items": []] }

    func sendSnapshot(_ s: Session) {
        s.conn.sendJSON(["type": "panel.snapshot", "rev": panelRev, "context": contextJSON(), "strip": stripJSON(),
                         "deck": deckJSON(), "apps": appsCache])
    }

    func broadcastPatch(_ set: JSONObject) {
        let base = panelRev
        panelRev += 1
        let msg: JSONObject = ["type": "panel.patch", "rev": panelRev, "base_rev": base, "set": set]
        let text = jsonString(msg)
        for s in authedSessions() { s.conn.send(text) }
    }

    // MARK: 上下文

    /// 前台应用变化（真实通知或 ctl context）。
    public func frontAppChanged(bundleId: String, name: String, source: String) {
        guard bundleId != context.bundleId || name != context.name || source == "ctl" else { return }
        context = (bundleId, name)
        applyContext(force: false)
        log("context: \(bundleId) → panel \(currentPanel?.id ?? "none") (\(source))")
    }

    func applyContext(force: Bool) {
        currentPanel = panels.select(bundleId: context.bundleId)
        broadcastPatch(["context": contextJSON(), "strip": stripJSON(), "deck": deckJSON()])
    }

    // MARK: 应用列表

    public func refreshApps(reason: String) {
        let fresh = appCatalog.appsJSON(favorites: settings.favorites)
        if !NSDictionary(dictionary: fresh).isEqual(to: appsCache) {
            appsCache = fresh
            broadcastPatch(["apps": appsCache])
        }
    }

    // MARK: 系统读数（§10）

    func sampleSys() -> JSONObject {
        let snap = sysMonitor.snapshot()
        lastSys = snap
        return snap
    }

    func sendSys(to list: [Session]) {
        var snap = lastSys ?? sampleSys()
        snap["ts"] = nowMs()
        let text = jsonString(snap)
        for s in list { s.conn.send(text) }
    }

    func periodicHooks() {
        let snap = sampleSys()
        let subs = authedSessions().filter { $0.sysSubscribed }
        if !subs.isEmpty {
            let text = jsonString(snap)
            for s in subs { s.conn.send(text) }
        }
    }

    func startPanels() {
        loadKeymap()
        _ = sysMonitor.cpu()   // 第一次采样，之后才有差值
        if let (b, n) = AppCatalog.frontmost() { context = (b, n) }
        appsCache = appCatalog.appsJSON(favorites: settings.favorites)
        reloadPanels()
        // reloadPanels 里 applyContext 会把 rev 加一，启动时归零以免看起来奇怪
        panelRev = 1
    }
}
