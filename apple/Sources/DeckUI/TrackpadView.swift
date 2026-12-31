import SwiftUI
import DeckCore
import QuartzCore

/// 触控板页：一块浮起的玻璃托盘，中间一口内凹的井，照搬 duo-app `KeyboardDeck.trackpad`（KeyboardDeck.swift:79-89）。
/// 井本身不动：手指按着的表面要稳。反馈是触感（拖动开始 light、右键 medium，Mirror.swift:1067、1082）
/// 加手指划过的痕迹（TrailCanvas，Windows 式划痕；画在单独一层，不挡触摸）。
/// 点 = 左键，两指点 = 右键，点一下紧接着按住拖 = 拖拽，两指滚动带惯性，捏合/旋转/三四指照 Mac 触控板。
struct TrackpadView: View {
    let store: DeckStore
    @Environment(\.motion) private var motion

    var body: some View {
        TrackpadWell(store: store)
            .padding(9)
            .tray()
    }
}

/// 内凹的井 + 触摸面。键盘托盘里的触控板也用它。
struct TrackpadWell: View {
    let store: DeckStore
    var radius: CGFloat = 14
    @Environment(\.motion) private var motion
    @State private var trail = TrailModel()

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape.fill(Theme.padFill)
            // 井：上沿暗（阴影）、下沿亮（反光），跟键帽的边反过来（Duo KeyboardDeck.swift:82-84）
            .overlay(shape.strokeBorder(LinearGradient(colors: [Color.black.opacity(0.35), Color.white.opacity(0.1)],
                                                       startPoint: .top, endPoint: .bottom), lineWidth: 0.8))
            .overlay { TrailCanvas(model: trail, width: motion.trailWidth, alpha: motion.trailAlpha).clipShape(shape) }
            .overlay { TouchSurface(store: store, trail: trail) }
            .onChange(of: motion, initial: true) { _, m in trail.life = m.trailOn ? m.trailLife : 0 }
            #if DEBUG
            .task { await TrailSeed.run(trail) }
            #endif
            .onAppear { let m = motion; store.onTrackpad = { Self.feel($0, m) } }
            .onChange(of: motion) { _, m in store.onTrackpad = { Self.feel($0, m) } }
            .accessibilityElement().accessibilityLabel(tr("Trackpad"))
    }

    @MainActor private static func feel(_ e: TrackpadFeedback, _ m: MotionSettings) {
        switch e {
        case .dragBegan: m.impact(.light)
        case .rightTap: m.impact(.medium)
        default: break
        }
    }
}

#if os(iOS)
import UIKit
private struct TouchSurface: UIViewRepresentable {
    let store: DeckStore
    let trail: TrailModel
    func makeUIView(context: Context) -> TouchView { TouchView(store: store, trail: trail) }
    func updateUIView(_ view: TouchView, context: Context) {}
    static func dismantleUIView(_ view: TouchView, coordinator: ()) { view.stop() }
}

/// 逐指转发给 DeckCore 的手势状态机（参数照 Duo Mirror.swift 的 ScrollStream / ScrollGlide / TwoFingerLock / accel）。
/// CADisplayLink 每帧 tick：两指右键延迟、惯性都靠它推。
private final class TouchView: UIView {
    let store: DeckStore
    let trail: TrailModel
    private var link: CADisplayLink?
    private var ids: [ObjectIdentifier: Int] = [:]
    private var serial = 0
    init(store: DeckStore, trail: TrailModel) {
        self.store = store
        self.trail = trail
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
    }
    required init?(coder: NSCoder) { nil }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { stop(); return }
        guard link == nil else { return }
        link = CADisplayLink(target: self, selector: #selector(frameTick))
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link?.add(to: .main, forMode: .common)
    }
    func stop() {
        link?.invalidate(); link = nil
        for id in ids.values { store.touchUp(id: id, t: CACurrentMediaTime(), cancelled: true) }
        ids.removeAll()
    }
    @objc private func frameTick(_ sender: CADisplayLink) { store.tick(t: sender.timestamp) }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            serial += 1; ids[ObjectIdentifier(touch)] = serial
            let p = touch.location(in: self)
            store.touchDown(id: serial, x: p.x, y: p.y, t: touch.timestamp)
            trail.down(serial, p)
        }
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let id = ids[ObjectIdentifier(touch)] else { continue }
            // 合并的中间点也送进去：120Hz 屏上手指快划时一帧有好几个点，只取最后一个会丢细节
            for c in event?.coalescedTouches(for: touch) ?? [touch] {
                let p = c.location(in: self)
                store.touchMove(id: id, x: p.x, y: p.y, t: c.timestamp)
                trail.move(id, p)
            }
        }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches, false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches, true) }
    private func finish(_ touches: Set<UITouch>, _ cancelled: Bool) {
        for touch in touches {
            if let id = ids.removeValue(forKey: ObjectIdentifier(touch)) {
                store.touchUp(id: id, t: touch.timestamp, cancelled: cancelled)
                trail.up(id)
            }
        }
    }
}
#else
import AppKit
private struct TouchSurface: NSViewRepresentable {
    let store: DeckStore
    let trail: TrailModel
    func makeNSView(context: Context) -> TouchView { TouchView(store: store, trail: trail) }
    func updateNSView(_ view: TouchView, context: Context) {}
    static func dismantleNSView(_ view: TouchView, coordinator: ()) { view.stop() }
}

/// Thor 下屏的触摸面。只收直接触摸（手指点在屏上），坐标用 `location(in:)`：
/// `normalizedPosition` 是按整块触摸屏算的，井不占满屏、内容又放大过时会偏。
/// 没有触摸屏的机器上用鼠标顶替一根手指。
final class TouchView: NSView {
    let store: DeckStore
    let trail: TrailModel
    private var link: CADisplayLink?
    /// 手指 → 编号。identity 每次事件给的可能是新对象，按相等比较，编号自己发，从按下到抬起不变
    private var ids: [AnyHashable: Int] = [:]
    private var serial = 0
    /// 鼠标顶替的那根手指
    private var mouse: Int?
    /// 最近一次触摸事件的时刻：系统会给触摸再合成鼠标事件，挨着触摸来的鼠标不算
    private var lastTouch = -Double.infinity
    static let mouseAfterTouch = 0.5

    init(store: DeckStore, trail: TrailModel) {
        self.store = store
        self.trail = trail
        super.init(frame: .zero)
        allowedTouchTypes = [.direct]
    }
    required init?(coder: NSCoder) { nil }

    /// y 向下，跟 SwiftUI 和手势状态机一致；`location(in:)` 按视图坐标给，不用再翻
    override var isFlipped: Bool { true }
    /// 面板永远不是 key window，每一下都是「第一下」
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow !== window { cancelAll() }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate(); link = nil
        guard window != nil else { return }
        link = displayLink(target: self, selector: #selector(frameTick))
        link?.add(to: .main, forMode: .common)
    }
    func stop() {
        link?.invalidate(); link = nil
        cancelAll()
    }
    @objc private func frameTick(_ sender: CADisplayLink) { store.tick(t: sender.timestamp) }

    /// 按住的手指（和鼠标）全部取消
    private func cancelAll() {
        let t = CACurrentMediaTime()
        for id in ids.values.sorted() { up(id, t, cancelled: true) }
        ids.removeAll()
        if let m = mouse { mouse = nil; up(m, t, cancelled: true) }
    }

    // MARK: 触摸
    override func touchesBegan(with event: NSEvent) { forward(event, .began) }
    override func touchesMoved(with event: NSEvent) { forward(event, .moved) }
    override func touchesEnded(with event: NSEvent) { forward(event, .ended) }
    override func touchesCancelled(with event: NSEvent) { forward(event, .cancelled) }
    private func forward(_ event: NSEvent, _ phase: NSTouch.Phase) {
        handle(event.touches(matching: phase, in: self), phase, t: event.timestamp)
    }

    func handle(_ touches: Set<NSTouch>, _ phase: NSTouch.Phase, t: Double) {
        guard !touches.isEmpty else { return }
        lastTouch = t
        // 合成的鼠标先到：把它按下的那根撤掉，这次触摸只走触摸
        if let m = mouse { mouse = nil; up(m, t, cancelled: true) }
        for touch in touches {
            let key = AnyHashable(touch.identity as! NSObject)
            switch phase {
            case .began:
                if let old = ids[key] { up(old, t, cancelled: true) }
                serial += 1; ids[key] = serial
                down(serial, touch.location(in: self), t)
            case .moved:
                if let id = ids[key] { move(id, touch.location(in: self), t) }
            default:
                if let id = ids.removeValue(forKey: key) { up(id, t, cancelled: phase == .cancelled) }
            }
        }
    }

    // MARK: 鼠标顶替单指
    override func mouseDown(with event: NSEvent) {
        guard ids.isEmpty, mouse == nil, event.timestamp - lastTouch >= Self.mouseAfterTouch else { return }
        serial += 1; mouse = serial
        down(serial, convert(event.locationInWindow, from: nil), event.timestamp)
    }
    override func mouseDragged(with event: NSEvent) {
        if let m = mouse { move(m, convert(event.locationInWindow, from: nil), event.timestamp) }
    }
    override func mouseUp(with event: NSEvent) {
        if let m = mouse { mouse = nil; up(m, event.timestamp, cancelled: false) }
    }

    private func down(_ id: Int, _ p: CGPoint, _ t: Double) { store.touchDown(id: id, x: p.x, y: p.y, t: t); trail.down(id, p) }
    private func move(_ id: Int, _ p: CGPoint, _ t: Double) { store.touchMove(id: id, x: p.x, y: p.y, t: t); trail.move(id, p) }
    private func up(_ id: Int, _ t: Double, cancelled: Bool) { store.touchUp(id: id, t: t, cancelled: cancelled); trail.up(id) }
}
#endif
