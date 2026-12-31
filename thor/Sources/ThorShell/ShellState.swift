import AppKit
import DeckCore

/// `thor-state.json`：体检命令读它。只放状态，不放凭据。
enum ShellState {
    static func json(conn: ConnState, ax: Bool, panel: CGRect?, screens: [ScreenInfo], hidden: Bool = false, pid: Int32 = getpid()) -> [String: Any] {
        func a(_ r: CGRect) -> [Int] { [r.minX, r.minY, r.width, r.height].map { Int($0.rounded()) } }
        var o: [String: Any] = ["pid": Int(pid), "conn": word(conn), "ax": ax, "screens": screens.map {
            ["id": Int($0.id), "uuid": $0.uuid, "name": $0.name, "main": $0.main, "frame": a($0.frame)] as [String: Any]
        }]
        if hidden { o["hidden"] = true }
        if let p = panel {
            o["panel"] = a(p)
            // 面板在哪块屏：看中心点
            if let s = screens.first(where: { $0.frame.contains(CGPoint(x: p.midX, y: p.midY)) }) {
                o["display"] = "\(s.name) id=\(s.id) \(s.uuid)"
                o["display_main"] = s.main
                o["covers"] = a(s.frame) == a(p)
            }
        }
        return o
    }

    static func word(_ c: ConnState) -> String {
        switch c {
        case .connected: "connected"
        case .connecting: "connecting"
        case .reconnecting: "reconnecting"
        case .failed: "failed"
        case .unpaired, .pairing, .awaitingApproval: "waiting for host"
        }
    }
}
