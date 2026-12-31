// 触控板手势状态机：逐行照搬 早先网页版的 gesture.ts（它照搬 duo-app Mirror.swift 的
// ScrollStream / ScrollGlide / TwoFingerLock / accel），另加三/四指 dock 手势（Mirror.swift MultiSwipe）。
//
// 与网页版的差别只在「时间从哪来」：网页版用 performance.now / setTimeout / requestAnimationFrame，
// 这里所有时间由调用方给（秒），状态机内不读时钟、不建 Timer：
// - setTimeout → 截止时间（timerDue / rightDue），在每个入口（down/move/up/tick）先按传入时间把到期的触发掉；
// - requestAnimationFrame（两指合帧、惯性帧）→ tick(t:)，由 UI 层的显示链接每帧调用。
// 内部单位与网页版一致：毫秒、点（= 网页版的 CSS px）。
import Foundation

/// 参数表，原样照搬 gesture.ts 的 P
enum GestureParams {
    static let tapSlop = 8.0          // px，轻点总位移上限；单指移动也要先过这个门槛才开始发 move
    static let tapMs = 250.0          // 单指轻点按住上限
    static let twoTapMs = 300.0       // 两指轻点按住上限
    static let tapHoldGapMs = 300.0   // 点一下紧接着按住：第二次按下距上次抬起
    static let tapHoldMs = 150.0      // 第二下按够这么久不抬才算拖（更快抬起就是普通双击）
    static let longPressMs = 400.0
    static let smartGapMs = 300.0     // 两指轻点两下的间隔
    static let panSlop = 14.0         // 两指：平移门槛 px
    static let scaleSlop = 0.08       // 两指：指间距变化
    static let rotSlop = 0.26         // 两指：转角（弧度）
    static let scrollGain = 2.0
    static let glideMin = 150.0       // px/s，松手快于这个才有惯性
    static let glideDecay = 0.96      // 每 1/60 秒
    static let glideStop = 0.3        // 速度/60 小于这个停
    static let velWindowMs = 100.0
    // 三/四指（Mirror.swift MultiSwipe）
    static let multiSlop = 18.0
    static let multiPinchSlop = 24.0
}
private typealias P = GestureParams

/// 加速曲线：v = 本次位移，k = min(4, 1.4 + v*0.12)，再乘灵敏度
func accel(_ dx: Double, _ dy: Double, _ sens: Double) -> (Double, Double) {
    let v = hypot(dx, dy)
    let k = min(4, 1.4 + v * 0.12) * sens
    return (dx * k, dy * k)
}

/// 带相位的连续滚动：整像素，零头攒到下一帧；只给真正开过头的那段发结束
struct ScrollStream {
    enum Mode { case none, g, m }
    private var open: Mode = .none
    private var mode: Mode = .none
    private var cx = 0.0
    private var cy = 0.0

    mutating func begin() -> [PointerMsg] { let m = close(); mode = .g; cx = 0; cy = 0; return m }
    mutating func coast() -> [PointerMsg] { let m = close(); mode = .m; return m }
    mutating func end() -> [PointerMsg] { close() }
    var active: Bool { mode != .none }

    mutating func delta(_ dx: Double, _ dy: Double) -> PointerMsg? {
        if mode == .none { return nil }
        cx += dx; cy += dy
        let ix = cx.rounded(.towardZero), iy = cy.rounded(.towardZero)
        if ix == 0 && iy == 0 { return nil }
        cx -= ix; cy -= iy
        let first = open != mode
        open = mode
        let phase: ScrollPhase = mode == .g ? (first ? .b : .c) : (first ? .mb : .mc)
        return .scroll(dx: ix + 0, dy: iy + 0, phase: phase)
    }

    private mutating func close() -> [PointerMsg] {
        let o = open
        open = .none; mode = .none
        if o == .g { return [.scroll(dx: 0, dy: 0, phase: .e)] }
        if o == .m { return [.scroll(dx: 0, dy: 0, phase: .me)] }
        return []
    }
}

/// 触控板手势状态机。DeckStore 调 down/move/up/tick（秒）。
@MainActor
final class TrackpadDriver {
    private struct Pt { var x: Double; var y: Double; var x0: Double; var y0: Double; var t0: Double }
    private enum Kind { case scroll, pinch, rotate }
    private enum State {
        case idle
        case pending   // 单指按下，还没过门槛
        case move      // 单指在移光标
        case tap2      // 点一下后紧接着又按下，等着看是双击还是拖
        case drag      // 左键按着在拖（长按 / 点一下再按住拖）
        case two       // 两指
        case multi     // 三指及以上：dock 手势（只做反馈）
        case spent     // 这一把作废，等所有手指抬起
    }
    private enum TimerAction { case startDragFresh, longPress }

    // —— 环境（网页版的 Env）——
    var send: (PointerMsg) -> Void = { _ in }
    var sens: () -> Double = { 1 }
    var feedback: (TrackpadFeedback) -> Void = { _ in }
    var vibrate: () -> Void = {}
    /// 轻点按住上限（毫秒）。Thor 上设成长按的门槛：两者之间松手原来什么都不发
    var tapMs = GestureParams.tapMs
    var twoTapMs = GestureParams.twoTapMs
    var onDragLockChange: (Bool) -> Void = { _ in }
    /// 触控板大小（点），dock 手势的进度换算用
    var box: (w: Double, h: Double) = (400, 400)

    // 网页版 Map 保持插入顺序，两指取前两根；这里用数组记顺序
    private var pts: [Int: Pt] = [:]
    private var order: [Int] = []
    private var state: State = .idle
    private var t0 = 0.0
    private var pending: (Double, Double) = (0, 0)
    private var timerDue: Double? = nil
    private var timerAction: TimerAction = .longPress
    private var lastTapUp = -1e9
    private var dragFresh = false
    // 两指
    private var kind: Kind? = nil
    private var twoT0 = 0.0
    private var twoMoved = false
    private var d0 = 0.0, a0 = 0.0, c0: (Double, Double) = (0, 0)
    private var prevScale = 1.0, prevAngle = 0.0, prevC: (Double, Double) = (0, 0)
    private var samples: [(t: Double, x: Double, y: Double)] = []
    private var stream = ScrollStream()
    private var rightDue: Double? = nil
    private var rightPending = false
    private var rightPos: (Double, Double) = (0, 0)
    private var lastTwoTapUp = -1e9
    private var twoIsSecondTap = false
    // 惯性
    private var gliding = false
    private var glideV: (Double, Double) = (0, 0)
    private var glideT = 0.0
    /// 网页版的 twoFrame：两指/多指移动攒到下一帧一起算
    private var frameDirty = false
    // 多指
    private var multiFingers = 0
    private var multiC0: (Double, Double) = (0, 0)
    private var multiAxis: Character? = nil   // h / v / p
    private var multiSpread0: Double? = nil
    private var multiLast = 0.0

    /// 拖动锁定（下方按钮）：锁着时单指只移动，轻点一下解锁
    private(set) var dragLocked = false

    init() {}

    var fingers: Int { pts.count }
    var isFreshDrag: Bool { state == .drag && dragFresh }

    // MARK: 入口（秒）

    func down(id: Int, x: Double, y: Double, t: Double) {
        let now = t * 1000
        advance(now)
        stopGlide(true)
        if pts[id] == nil { order.append(id) }
        pts[id] = Pt(x: x, y: y, x0: x, y0: y, t0: now)
        let n = pts.count
        if n == 1 {
            // 不在这里结算等着的右键：可能是两指第二下的第一根手指
            t0 = now
            pending = (0, 0)
            if dragLocked { state = .pending; return }
            if now - lastTapUp < P.tapHoldGapMs {
                state = .tap2
                setTimer(now + P.tapHoldMs, .startDragFresh)
            } else {
                state = .pending
                setTimer(now + P.longPressMs, .longPress)
            }
            return
        }
        if n == 2 {
            if state == .drag || state == .spent || dragLocked { state = state == .drag ? .drag : .spent; return }
            timerDue = nil
            beginTwo(now)
            return
        }
        // 三指及以上：收尾正在进行的两指手势；网页版这一把作废，这里转成 dock 手势（只做反馈，不发协议消息）
        if state == .two { endTwo(false, now) }
        if state == .multi && multiAxis == nil { beginMulti(n) }
        else if state != .drag && state != .multi {
            if dragLocked || state == .spent { state = .spent } else { beginMulti(n) }
        }
    }

    func move(id: Int, x: Double, y: Double, t: Double) {
        let now = t * 1000
        advance(now)
        guard var p = pts[id] else { return }
        let dx = x - p.x, dy = y - p.y
        p.x = x; p.y = y
        pts[id] = p
        if dx == 0 && dy == 0 { return }
        switch state {
        case .pending, .tap2:
            let a = accel(dx, dy, sens())
            pending.0 += a.0; pending.1 += a.1
            if hypot(p.x - p.x0, p.y - p.y0) >= P.tapSlop {
                timerDue = nil
                if state == .tap2 { startDrag(true) } else { state = .move }
                flushPending()
            }
        case .move, .drag:
            if pts.count != 1 { break }
            let a = accel(dx, dy, sens())
            send(.move(dx: a.0, dy: a.1))
        case .two, .multi:
            // 多根手指的移动是一根一根来的，只更新一根时算出来的转角是假的；攒到下一帧一起算
            frameDirty = true
        default: break
        }
    }

    func up(id: Int, t: Double, cancelled: Bool) {
        let now = t * 1000
        advance(now)
        guard let p = pts[id] else { return }
        if frameDirty { frameDirty = false; if state == .two { moveTwo(now) } else if state == .multi { moveMulti() } }
        pts[id] = nil
        order.removeAll { $0 == id }
        switch state {
        case .pending, .tap2:
            timerDue = nil
            flushRight()
            let still = hypot(p.x - p.x0, p.y - p.y0) < P.tapSlop
            if dragLocked {
                if still && now - t0 < tapMs && !cancelled { setDragLock(false) }
            } else if !cancelled && still && now - t0 < tapMs {
                send(.button(right: false, down: true, fresh: false))
                send(.button(right: false, down: false, fresh: false))
                feedback(.tap(x: p.x, y: p.y))
                lastTapUp = state == .pending ? now : -1e9 // 双击之后不再接「点一下再按住」
            }
            state = .idle
        case .move: state = .idle
        case .drag:
            if pts.isEmpty {
                send(.button(right: false, down: false, fresh: false))
                feedback(.dragEnded)
                state = .idle
            }
        case .two:
            endTwo(!cancelled, now)
            state = pts.isEmpty ? .idle : .spent
        case .multi:
            endMulti(cancelled)
            state = pts.isEmpty ? .idle : .spent
        default:
            if pts.isEmpty { state = .idle }
        }
    }

    /// 每帧调用：到期的延迟判定、两指合帧、惯性
    func tick(t: Double) {
        let now = t * 1000
        advance(now)
        if frameDirty {
            frameDirty = false
            if state == .two { moveTwo(now) } else if state == .multi { moveMulti() }
        }
        if gliding { glideFrame(now) }
    }

    /// 切页、页面隐藏、断线：静默复位（Host 那边由 release_all 收尾）
    func reset() {
        timerDue = nil
        rightDue = nil
        rightPending = false
        gliding = false
        frameDirty = false
        stream = ScrollStream()
        pts.removeAll(); order.removeAll()
        state = .idle
        kind = nil
        multiAxis = nil
        if dragLocked { dragLocked = false; onDragLockChange(false) }
    }

    func setDragLock(_ on: Bool) {
        if on == dragLocked { return }
        dragLocked = on
        send(.button(right: false, down: on, fresh: false))
        onDragLockChange(on)
    }

    // MARK: 定时器（截止时间）

    private func setTimer(_ due: Double, _ a: TimerAction) { timerDue = due; timerAction = a }

    /// 把 now 之前到期的「setTimeout」按到期顺序触发
    private func advance(_ now: Double) {
        while true {
            let a = timerDue.flatMap { $0 <= now ? $0 : nil }
            let b = rightDue.flatMap { $0 <= now ? $0 : nil }
            if a == nil && b == nil { return }
            if let a, b == nil || a <= b! {
                timerDue = nil
                switch timerAction {
                case .startDragFresh: startDrag(true)
                case .longPress: longPress()
                }
                _ = a
            } else {
                rightDue = nil
                flushRight()
            }
        }
    }

    // MARK: 单指

    private func flushPending() {
        flushRight()
        let (dx, dy) = pending
        pending = (0, 0)
        if dx != 0 || dy != 0 { send(.move(dx: dx, dy: dy)) }
    }

    private func longPress() {
        if state != .pending || pts.count != 1 { return }
        startDrag(false)
        vibrate()
    }

    private func startDrag(_ fresh: Bool) {
        if pts.count != 1 { return }
        state = .drag
        dragFresh = fresh
        flushRight()
        send(.button(right: false, down: true, fresh: fresh))
        feedback(.dragBegan)
        flushPending()
    }

    // MARK: 两指

    private func two() -> (Pt, Pt) { (pts[order[0]]!, pts[order[1]]!) }

    private func beginTwo(_ now: Double) {
        state = .two
        kind = nil
        twoT0 = now
        twoMoved = false
        let (a, b) = two()
        d0 = max(1, hypot(b.x - a.x, b.y - a.y))
        a0 = atan2(b.y - a.y, b.x - a.x)
        c0 = ((a.x + b.x) / 2, (a.y + b.y) / 2)
        prevC = c0
        prevScale = 1; prevAngle = 0
        samples = [(now, c0.0, c0.1)]
        twoIsSecondTap = rightPending && now - lastTwoTapUp < P.smartGapMs
        if twoIsSecondTap { rightDue = nil }
    }

    private func moveTwo(_ now: Double) {
        if pts.count != 2 { return }
        let (a, b) = two()
        let c = ((a.x + b.x) / 2, (a.y + b.y) / 2)
        let scale = hypot(b.x - a.x, b.y - a.y) / d0
        var ang = atan2(b.y - a.y, b.x - a.x) - a0
        while ang > .pi { ang -= 2 * .pi }
        while ang < -.pi { ang += 2 * .pi }
        let pan = hypot(c.0 - c0.0, c.1 - c0.1)
        if hypot(a.x - a.x0, a.y - a.y0) >= P.tapSlop || hypot(b.x - b.x0, b.y - b.y0) >= P.tapSlop { twoMoved = true }
        if kind == nil {
            if abs(ang) > P.rotSlop { kind = .rotate }
            else if abs(scale - 1) > P.scaleSlop { kind = .pinch }
            else if pan > P.panSlop { kind = .scroll }
            if let k = kind {
                flushRight()
                switch k {
                case .scroll: emit(stream.begin())
                case .pinch: send(.magnify(phase: .b, v: 0))
                case .rotate: send(.rotate(phase: .b, v: 0))
                }
            }
        }
        // 过门槛这一帧的增量也发，不然要多拖一截才有反应
        switch kind {
        case .scroll?:
            if let m = stream.delta((c.0 - prevC.0) * P.scrollGain, (c.1 - prevC.1) * P.scrollGain) { sendScroll(m) }
        case .pinch?:
            let v = scale - prevScale
            if v != 0 { send(.magnify(phase: .c, v: v)) }
            feedback(.pinch(scale: scale))
        case .rotate?:
            let v = -(ang - prevAngle) * 180 / .pi // 屏幕 y 向下，角度增大是顺时针；Mac 逆时针为正，单位度
            if v != 0 { send(.rotate(phase: .c, v: v)) }
            feedback(.rotate(radians: -ang))
        case nil: break
        }
        prevC = c; prevScale = scale; prevAngle = ang
        samples.append((now, c.0, c.1))
        while samples.count > 2 && now - samples[0].t > P.velWindowMs { samples.removeFirst() }
    }

    private func endTwo(_ normal: Bool, _ now: Double) {
        let k = kind
        kind = nil
        switch k {
        case .scroll?:
            emit(stream.end())
            let v = velocity(now)
            if normal && hypot(v.0, v.1) > P.glideMin { startGlide(v, now) } else { feedback(.scrollEnded) }
        case .pinch?:
            send(.magnify(phase: .e, v: 0)); feedback(.gestureEnded)
        case .rotate?:
            send(.rotate(phase: .e, v: 0)); feedback(.gestureEnded)
        case nil:
            if normal && !twoMoved && now - twoT0 < twoTapMs {
                // 两指轻点：先不发右键，等一下看有没有第二下（智能缩放）
                if twoIsSecondTap {
                    rightPending = false
                    // 智能缩放是一次性的；phase 用 e，免得 Host 那边留一个没收尾的手势
                    send(.smartZoom)
                    lastTwoTapUp = -1e9
                } else {
                    rightPending = true
                    rightPos = c0
                    lastTwoTapUp = now
                    rightDue = now + P.smartGapMs
                }
                return
            }
        }
        flushRight()
    }

    private func flushRight() {
        rightDue = nil
        if !rightPending { return }
        rightPending = false
        send(.button(right: true, down: true, fresh: false))
        send(.button(right: true, down: false, fresh: false))
        feedback(.rightTap(x: rightPos.0, y: rightPos.1))
    }

    private func velocity(_ now: Double) -> (Double, Double) {
        let s = samples
        if s.count < 2 { return (0, 0) }
        let last = s[s.count - 1]
        if now - last.t > 60 { return (0, 0) } // 停住了再抬手，不滑
        var first = s[0]
        for q in s where last.t - q.t <= P.velWindowMs { first = q; break }
        let dt = (last.t - first.t) / 1000
        if dt <= 0 { return (0, 0) }
        return ((last.x - first.x) / dt, (last.y - first.y) / dt)
    }

    // MARK: 惯性

    private func startGlide(_ v: (Double, Double), _ now: Double) {
        emit(stream.coast())
        glideV = v
        glideT = now
        gliding = true
    }

    private func glideFrame(_ now: Double) {
        let dt = min(0.1, (now - glideT) / 1000)
        glideT = now
        if dt > 0 {
            let k = pow(P.glideDecay, dt * 60)
            glideV = (glideV.0 * k, glideV.1 * k)
            if hypot(glideV.0, glideV.1) / 60 < P.glideStop { stopGlide(true); return }
            if let m = stream.delta(glideV.0 * dt * P.scrollGain, glideV.1 * dt * P.scrollGain) { sendScroll(m) }
        }
    }

    /// 手指再按下立刻收掉惯性（补 me）
    private func stopGlide(_ emitEnd: Bool) {
        if !gliding { return }
        gliding = false
        let m = stream.end()
        if emitEnd { emit(m) }
        feedback(.scrollEnded)
    }

    private func emit(_ ms: [PointerMsg]) { for m in ms { send(m) } }

    private func sendScroll(_ m: PointerMsg) {
        send(m)
        if case let .scroll(dx, dy, ph) = m { feedback(.scroll(dx: dx, dy: dy, momentum: ph == .mb || ph == .mc)) }
    }

    // MARK: 三/四指（Mirror.swift MultiSwipe；协议 v1 没有对应消息，只给 UI 反馈）

    private func centroid() -> (Double, Double) {
        let n = Double(pts.count)
        return (pts.values.reduce(0) { $0 + $1.x } / n, pts.values.reduce(0) { $0 + $1.y } / n)
    }
    private func spread() -> Double {
        let c = centroid()
        return pts.values.reduce(0) { $0 + hypot($1.x - c.0, $1.y - c.1) } / Double(pts.count)
    }

    private func beginMulti(_ n: Int) {
        state = .multi
        timerDue = nil
        multiFingers = n
        multiC0 = centroid()
        multiAxis = nil
        multiSpread0 = spread()
        multiLast = 0
    }

    private func moveMulti() {
        guard pts.count == multiFingers, multiFingers >= 3 else { return }
        let c = centroid()
        let t = (c.0 - multiC0.0, c.1 - multiC0.1)
        let s = spread()
        if multiAxis == nil {
            if multiFingers >= 4, let s0 = multiSpread0, abs(s - s0) > P.multiPinchSlop { multiAxis = "p" }
            else if hypot(t.0, t.1) > P.multiSlop { multiAxis = abs(t.0) >= abs(t.1) ? "h" : "v" }
            guard multiAxis != nil else { return }
        }
        multiLast = multiCoord(t, s)
        if multiAxis != "p" {
            feedback(.dock(fingers: multiFingers, horizontal: multiAxis == "h", progress: max(-1, min(1, multiLast)), ended: false))
        }
    }

    private func multiCoord(_ t: (Double, Double), _ s: Double) -> Double {
        switch multiAxis {
        case "h": return -t.0 / (box.w / 2)
        case "v": return -t.1 / (box.h / 2)
        default:
            guard let s0 = multiSpread0 else { return multiLast }
            return (s - s0) / (min(box.w, box.h) / 2.5)
        }
    }

    private func endMulti(_ cancelled: Bool) {
        defer { multiAxis = nil }
        guard let a = multiAxis, a != "p" else { return }
        feedback(.dock(fingers: multiFingers, horizontal: a == "h", progress: cancelled ? 0 : max(-1, min(1, multiLast)), ended: true))
    }
}
