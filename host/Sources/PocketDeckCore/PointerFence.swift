import Foundation
import CoreGraphics
import AppKit

/// 「指针不进某块屏」（Thor 下屏）。只算位置，不碰系统；坐标是 CGDisplayBounds 那套（左上原点，y 向下）。
struct PointerFence {
    /// 最近一次看到的、在允许区域里的位置
    private(set) var last: CGPoint?

    /// 限制在这些屏幕的并集内：在某块屏内就不动，否则取最近一块屏上的最近点。
    static func clamp(_ p: CGPoint, to rects: [CGRect]) -> CGPoint {
        if rects.isEmpty || rects.contains(where: { $0.contains(p) }) { return p }
        var best = p, bestD = Double.infinity
        for r in rects {
            let q = CGPoint(x: min(max(p.x, r.minX), r.maxX - 1), y: min(max(p.y, r.minY), r.maxY - 1))
            let d = Double(hypot(q.x - p.x, q.y - p.y))
            if d < bestD { bestD = d; best = q }
        }
        return best
    }

    /// 指针下一个位置。screens：全部屏；excluded：不许进的那块（nil = 不限制）。
    /// 光标已经在不许进的屏里（被触摸带过去的）：从上一次在外面的位置接着走，没有记录就取最近的边。
    /// 只剩不许进的那一块屏时不限制，否则指针没地方去。
    mutating func target(from cur: CGPoint, dx: Double = 0, dy: Double = 0, screens: [CGRect], excluded: CGRect?) -> CGPoint {
        let allowed = screens.filter { $0 != excluded }
        guard let ex = excluded, !allowed.isEmpty else {
            return Self.clamp(CGPoint(x: cur.x + dx, y: cur.y + dy), to: screens)
        }
        let start = ex.contains(cur) ? Self.clamp(last ?? cur, to: allowed) : cur
        let p = Self.clamp(CGPoint(x: start.x + dx, y: start.y + dy), to: allowed)
        last = p
        return p
    }

    /// 只记位置，不移动（别的鼠标在上屏动过之后，「最后位置」要跟上）
    mutating func observe(_ cur: CGPoint, screens: [CGRect], excluded: CGRect?) {
        if let ex = excluded, !ex.contains(cur), screens.contains(where: { $0.contains(cur) }) { last = cur }
    }
}

struct DisplayInfo: Equatable {
    var id: UInt32
    var uuid: String
    var bounds: CGRect
    var main: Bool

    /// 当前启用的显示器
    static func active() -> [DisplayInfo] {
        var n: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &n)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(max(n, 1)))
        CGGetActiveDisplayList(n, &ids, &n)
        return ids.prefix(Int(n)).map { id in
            let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue()
            return DisplayInfo(id: id, uuid: u.map { CFUUIDCreateString(nil, $0) as String } ?? "",
                               bounds: CGDisplayBounds(id), main: CGDisplayIsMain(id) != 0)
        }
    }

    /// 显示器标识：UUID（不分大小写）或十进制 CGDirectDisplayID
    func matches(_ key: String) -> Bool { (!uuid.isEmpty && uuid.lowercased() == key.lowercased()) || String(id) == key }
}

extension PDHost {
    /// 设置或清除「指针不进这块屏」。只放内存，Host 重启后回到 PD_POINTER_EXCLUDE。
    func setPointerExclude(_ key: String?) {
        guard key != pointerExclude else { return }
        pointerExclude = key
        postInjector.exclude = key
        log("pointer: exclude display \(key ?? "none")")
    }

    func pointerExcludeJSON() -> JSONObject {
        let ds = DisplayInfo.active()
        let hit = pointerExclude.map { k in ds.contains { $0.matches(k) } && ds.count > 1 } ?? false
        return ["ok": true, "display": pointerExclude ?? NSNull(), "active": hit,
                "displays": ds.map { ["id": Int($0.id), "uuid": $0.uuid, "main": $0.main,
                                      "bounds": [$0.bounds.minX, $0.bounds.minY, $0.bounds.width, $0.bounds.height].map(Double.init)] as JSONObject }]
    }
}
