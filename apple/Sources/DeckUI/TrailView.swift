import SwiftUI
import QuartzCore
import DeckCore

/// 划痕：手指划过的地方留一条会淡掉的尾巴，头上一个半透明圆点。触控板和 Touch Bar 共用。
///
/// 不拖慢输入：触摸只往不被观察的数组里追加点，不触发 SwiftUI 刷新；被观察的只有 `alive` 一位，
/// 第一指落下时翻成 true、尾巴全淡完再翻回 false。TimelineView 只在 alive 时按屏幕刷新率重画。
@MainActor @Observable final class TrailModel {
    private(set) var alive = false
    @ObservationIgnored var life: Double = 0.35
    /// 仅截图用：非 nil 时画面按这个时刻算年龄
    @ObservationIgnored var frozen: Double?
    var now: Double { frozen ?? CACurrentMediaTime() }
    @ObservationIgnored private var strokes: [Int: Stroke] = [:]
    @ObservationIgnored private var sleepToken = 0

    struct Pt { var p: CGPoint; var t: Double }
    struct Stroke { var pts: [Pt]; var upAt: Double? }

    func down(_ id: Int, _ p: CGPoint) {
        guard life > 0 else { return }
        strokes[id] = Stroke(pts: [Pt(p: p, t: CACurrentMediaTime())], upAt: nil)
        if !alive { alive = true }
    }

    func move(_ id: Int, _ p: CGPoint) {
        guard life > 0, var s = strokes[id], s.upAt == nil else { return }
        let now = CACurrentMediaTime()
        if let last = s.pts.last, hypot(last.p.x - p.x, last.p.y - p.y) < 1 { return }
        s.pts.append(Pt(p: p, t: now))
        Self.prune(&s, now: now, life: life)
        strokes[id] = s
    }

    func up(_ id: Int) {
        guard var s = strokes[id] else { return }
        s.upAt = CACurrentMediaTime()
        strokes[id] = s
        scheduleSleep()
    }

    /// 给 Canvas 画：去掉过期的点（按着不动时留最后一个点给圆点用）
    func snapshot(now: Double) -> [Stroke] {
        strokes.values.compactMap { s0 in
            var s = s0
            Self.prune(&s, now: now, life: life)
            if let u = s.upAt, now - u > life, s.pts.count <= 1 { return nil }
            return s
        }
    }

    private static func prune(_ s: inout Stroke, now: Double, life: Double) {
        let keep = s.pts.drop { now - $0.t > life }
        if keep.isEmpty, let last = s.pts.last { s.pts = [last] } else if keep.count != s.pts.count { s.pts = Array(keep) }
    }

    /// 所有手指都抬起、尾巴淡完之后停掉 TimelineView
    private func scheduleSleep() {
        sleepToken += 1
        let token = sleepToken, wait = life + 0.06
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, self.sleepToken == token else { return }
            let now = CACurrentMediaTime()
            self.strokes = self.strokes.filter { _, s in
                guard let u = s.upAt else { return true }
                return now - u <= self.life || (s.pts.last.map { now - $0.t <= self.life } ?? false)
            }
            if self.strokes.isEmpty { self.alive = false }
            else if self.strokes.values.allSatisfy({ $0.upAt != nil }) { self.scheduleSleep() }
        }
    }
}

/// 画划痕：一条连续的带子，每个采样点有自己的宽和透明度（越旧越细越淡）。
/// 相邻两点之间是一块四边形，共用一条边（法线取两侧线段的平均，拐角处按斜接放宽），
/// 所以接缝处不重叠、不会出现一颗颗深色接头，粗细也是逐点渐变不分段。
/// 头上的圆点用 `.copy` 盖在带子末端，圆点里不会透出底下的带子。
struct TrailCanvas: View {
    let model: TrailModel
    let width: Double
    let alpha: Double
    var color: Color = Theme.ink

    var body: some View {
        if model.alive {
            TimelineView(.animation) { tl in
                Canvas { ctx, _ in draw(ctx, now: model.now, tick: tl.date) }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func draw(_ ctx: GraphicsContext, now: Double, tick _: Date) {
        let life = max(0.01, model.life)
        for s in model.snapshot(now: now) {
            ctx.drawLayer { l in
                let pts = s.pts
                if pts.count > 1 {
                    let f = pts.map { max(0, min(1, 1 - (now - $0.t) / life)) }
                    // 宽度 = 按年龄变细 × 离尾巴 taper pt 以内再按长度收到 0（尾巴尖着结束，不是一刀切）
                    var dist = [0.0]
                    for i in 1..<pts.count { dist.append(dist[i - 1] + hypot(pts[i].p.x - pts[i - 1].p.x, pts[i].p.y - pts[i - 1].p.y)) }
                    let taper = max(1, min(40, dist.last! * 0.4))
                    let half = f.indices.map { i in width * (0.12 + 0.88 * f[i]) / 2 * min(1, dist[i] / taper) }
                    let n = Self.normals(pts.map(\.p))
                    for i in 0..<(pts.count - 1) {
                        guard max(f[i], f[i + 1]) > 0.01 else { continue }
                        // 每块往回伸 1pt 压住上一块，按旧→新的顺序用 .copy 画：重叠处新块直接替换旧块，
                        // 共用边的抗锯齿落在旧块内部，不会露缝也不会叠出亮线
                        let a0 = pts[i].p, p1 = pts[i + 1].p
                        let len = max(0.0001, hypot(p1.x - a0.x, p1.y - a0.y))
                        let back = i == 0 ? 0 : 1.0
                        let p0 = CGPoint(x: a0.x - (p1.x - a0.x) / len * back, y: a0.y - (p1.y - a0.y) / len * back)
                        var q = Path()
                        q.move(to: CGPoint(x: p0.x + n[i].dx * half[i], y: p0.y + n[i].dy * half[i]))
                        q.addLine(to: CGPoint(x: p1.x + n[i + 1].dx * half[i + 1], y: p1.y + n[i + 1].dy * half[i + 1]))
                        q.addLine(to: CGPoint(x: p1.x - n[i + 1].dx * half[i + 1], y: p1.y - n[i + 1].dy * half[i + 1]))
                        q.addLine(to: CGPoint(x: p0.x - n[i].dx * half[i], y: p0.y - n[i].dy * half[i]))
                        q.closeSubpath()
                        var band = l
                        band.blendMode = .copy
                        // 透明度沿这一段线性渐变（不是整块一个值），段与段之间没有台阶
                        band.fill(q, with: .linearGradient(Gradient(colors: [color.opacity(alpha * f[i]), color.opacity(alpha * f[i + 1])]),
                                                            startPoint: a0, endPoint: p1))
                    }
                }
                // 头上的圆点：按着时常亮，抬起后跟着淡掉、略微放大（单点一下也看得见）
                if let head = pts.last?.p {
                    let fade = s.upAt.map { max(0, 1 - (now - $0) / life) } ?? 1
                    guard fade > 0 else { return }
                    let d = width * (1.5 + (s.upAt == nil ? 0 : 0.4 * (1 - fade)))
                    let r = CGRect(x: head.x - d / 2, y: head.y - d / 2, width: d, height: d)
                    var dot = l
                    dot.blendMode = .copy
                    dot.fill(Path(ellipseIn: r), with: .color(color.opacity(alpha * 0.8 * fade)))
                    l.stroke(Path(ellipseIn: r.insetBy(dx: 0.5, dy: 0.5)), with: .color(color.opacity(min(1, alpha * 1.6) * fade)), lineWidth: 1)
                }
            }
        }
    }

    /// 每个点的单位法线：两侧线段法线的平均，再按斜接长度放大（上限 2 倍，急转弯不炸尖角）
    static func normals(_ p: [CGPoint]) -> [CGVector] {
        func seg(_ a: CGPoint, _ b: CGPoint) -> CGVector {
            let dx = b.x - a.x, dy = b.y - a.y, len = max(0.0001, hypot(dx, dy))
            return CGVector(dx: -dy / len, dy: dx / len)
        }
        return p.indices.map { i in
            let a = i > 0 ? seg(p[i - 1], p[i]) : nil
            let b = i < p.count - 1 ? seg(p[i], p[i + 1]) : nil
            guard let a, let b else { return (a ?? b) ?? CGVector(dx: 0, dy: 1) }
            let sx = a.dx + b.dx, sy = a.dy + b.dy, len = hypot(sx, sy)
            guard len > 0.0001 else { return a }
            let mx = sx / len, my = sy / len
            let cosHalf = max(0.5, mx * a.dx + my * a.dy)
            return CGVector(dx: mx / cosHalf, dy: my / cosHalf)
        }
    }
}

extension MotionSettings {
    /// 划痕开着：动效没关、保留时长 > 0
    var trailOn: Bool { enabled && trailLife > 0 }
}

#if DEBUG
/// 截图用：PD_SEED_TRAIL=1 时启动 1.5 s 后在触控板上划一道弧，结尾停住不抬手，再把时钟冻在划完那一刻
/// （截图要等 5 秒，不冻的话尾巴早淡完了）
enum TrailSeed {
    @MainActor static func run(_ m: TrailModel) async {
        guard ProcessInfo.processInfo.environment["PD_SEED_TRAIL"] == "1" else { return }
        try? await Task.sleep(for: .seconds(1.5))
        m.down(99, CGPoint(x: 40, y: 170))
        for i in 1...40 {
            let t = Double(i) / 40
            m.move(99, CGPoint(x: 40 + 280 * t, y: 170 - 120 * sin(t * .pi * 0.9)))
            try? await Task.sleep(for: .milliseconds(6))
        }
        m.frozen = CACurrentMediaTime()
    }
}
#endif
