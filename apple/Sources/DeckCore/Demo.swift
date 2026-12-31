// 假数据，给 SwiftUI 预览和 UI 开发用。不连网。
import Foundation

extension DeckStore {
    /// 连好的样子：终端在前台，面板 3×3，五个常用应用。
    public static func demo(conn: ConnState = .connected) -> DeckStore {
        let s = DeckStore(demo: ())
        s.conn = conn
        s.host = HostInfo(name: tr("My MacBook Pro"), os: "macOS 27.2", version: "0.2.0")
        s.pairedHostName = conn == .unpaired ? nil : tr("My MacBook Pro")
        s.context = AppContext(bundleID: "com.apple.Terminal", name: tr("Terminal"))
        s.strip = [
            Item(id: "t.esc", label: "Esc", icon: nil, action: .shortcut(keys: ["esc"])),
            Item(id: "t.tab", label: "Tab", icon: "arrow-right-to-line", action: .shortcut(keys: ["tab"])),
            Item(id: "t.cc", label: "⌃C", icon: nil, action: .shortcut(keys: ["ctrl", "c"])),
            Item(id: "t.up", label: tr("Last cmd"), icon: "arrow-up", action: .shortcut(keys: ["up"])),
            Item(id: "t.clear", label: tr("Clear"), icon: "eraser", action: .shortcut(keys: ["cmd", "k"])),
        ]
        s.deck = Deck(id: "terminal", title: tr("Terminal"), cols: 3, rows: 3, items: [
            Item(id: "d.newtab", label: tr("New tab"), icon: "plus", action: .shortcut(keys: ["cmd", "t"])),
            Item(id: "d.close", label: tr("Close tab"), icon: "x", action: .shortcut(keys: ["cmd", "w"])),
            Item(id: "d.split", label: tr("Split"), icon: "panel-left", action: .shortcut(keys: ["cmd", "d"])),
            Item(id: "d.find", label: tr("Find"), icon: "search", action: .shortcut(keys: ["cmd", "f"])),
            Item(id: "d.copy", label: tr("Copy"), icon: "copy", action: .shortcut(keys: ["cmd", "c"])),
            Item(id: "d.paste", label: tr("Paste"), icon: "clipboard", action: .shortcut(keys: ["cmd", "v"])),
            Item(id: "d.prev", label: tr("Previous"), icon: "chevron-left", action: .shortcut(keys: ["cmd", "shift", "["])),
            Item(id: "d.next", label: tr("Next"), icon: "chevron-right", action: .shortcut(keys: ["cmd", "shift", "]"])),
            Item(id: "d.lock", label: tr("Lock"), icon: "lock", action: .system(op: "lock_screen")),
        ])
        let names: [(String, String)] = [
            ("com.apple.Safari", "Safari"), ("com.apple.Terminal", tr("Terminal")), ("com.microsoft.VSCode", "VS Code"),
            ("com.apple.finder", tr("Finder")), ("com.apple.Music", tr("Music")),
        ]
        s.apps = Apps(
            favorites: names.map { AppEntry(bundleID: $0.0, name: $0.1, iconPNG: nil, running: $0.0 != "com.apple.Music",
                                            active: $0.0 == "com.apple.Terminal", pid: nil) },
            running: names.dropLast().enumerated().map { i, n in
                AppEntry(bundleID: n.0, name: n.1, iconPNG: nil, running: true, active: n.0 == "com.apple.Terminal", pid: 400 + i) })
        s.sys = SysReading(cpu: 0.18, memUsed: 21.4e9, memTotal: 64e9, batteryPct: 82, charging: false, temp: nil)
        s.rttMs = 7
        s.perf = .balanced
        s.demoTelemetry(true)
        s.inputSource = InputSourceInfo(id: "com.apple.inputmethod.SCIM.ITABC", name: tr("Pinyin - Simplified"), short: tr("Pinyin"))
        if let u = Bundle.module.url(forResource: "demo-touchbar", withExtension: "png") {
            s.touchBarPNG = try? Data(contentsOf: u); s.touchBarState = "live"
        }
        return s
    }

    /// 演示「前台应用变了」：换成 Safari 面板。UI 用它调换面板动画。
    public func demoSwitchContext() {
        guard isDemo else { return }
        if context?.bundleID == "com.apple.Safari" {
            let d = DeckStore.demo(); context = d.context; strip = d.strip; deck = d.deck; return
        }
        context = AppContext(bundleID: "com.apple.Safari", name: "Safari")
        strip = [
            Item(id: "b.back", label: tr("Back"), icon: "arrow-left", action: .shortcut(keys: ["cmd", "["])),
            Item(id: "b.fwd", label: tr("Forward"), icon: "arrow-right", action: .shortcut(keys: ["cmd", "]"])),
            Item(id: "b.reload", label: tr("Reload"), icon: "rotate-cw", action: .shortcut(keys: ["cmd", "r"])),
        ]
        deck = Deck(id: "browser", title: tr("Browser"), cols: 4, rows: 2, items: [
            Item(id: "b.tab", label: tr("New tab"), icon: "plus", action: .shortcut(keys: ["cmd", "t"])),
            Item(id: "b.close", label: tr("Close tab"), icon: "x", action: .shortcut(keys: ["cmd", "w"])),
            Item(id: "b.reopen", label: tr("Reopen"), icon: "history", action: .shortcut(keys: ["cmd", "shift", "t"])),
            Item(id: "b.find", label: tr("Find"), icon: "search", action: .shortcut(keys: ["cmd", "f"])),
            Item(id: "b.zin", label: tr("Zoom in"), icon: "zoom-in", action: .shortcut(keys: ["cmd", "="])),
            Item(id: "b.zout", label: tr("Zoom out"), icon: "zoom-out", action: .shortcut(keys: ["cmd", "-"])),
            Item(id: "b.dl", label: tr("Downloads"), icon: "download", action: .shortcut(keys: ["cmd", "opt", "l"])),
            Item(id: "b.home", label: tr("Home"), icon: "house", action: .shortcut(keys: ["cmd", "shift", "h"])),
        ])
    }

    /// 演示掉线/重连，调连接状态动效用
    public func demoSetConn(_ c: ConnState) { guard isDemo else { return }; conn = c }
    /// 演示没授权辅助功能
    public func demoSetAccess(_ on: Bool) { guard isDemo else { return }; axGranted = on }
    /// 演示触控板反馈
    public func demoFeedback(_ f: TrackpadFeedback) { onTrackpad(f) }
}
