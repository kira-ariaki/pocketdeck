import AppKit
import SwiftUI
import DeckCore
import DeckUI

/// 不抢焦点的面板：点它时前台应用和它的输入焦点都不变。做法参考 thor-control 的 OPDNonActivatingPanel，代码自己写。
final class DeckPanel: NSPanel {
    /// 内容放大几倍
    private(set) var zoom: CGFloat = 1
    /// 所在屏的倍率；nil = 问系统。截图和测试用它模拟 1x 屏
    var screenScale: CGFloat?

    init(dev: Bool) {
        super.init(contentRect: CGRect(origin: .zero, size: ThorMetrics.canvas), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isFloatingPanel = true
        // 下屏要盖住那块屏自己的菜单栏；开发窗口只浮在普通窗口上面
        level = dev ? .floating : .statusBar
        // transient：调度中心打开时系统把面板收走，退出后放回来。stationary 会一直盖着，下屏的触摸被调度中心拿走，看着像卡死
        collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary, .ignoresCycle]
        backgroundColor = .black
        hasShadow = false
        isMovable = false
        animationBehavior = .none
        title = "PocketDeck Thor"
    }

    private weak var store: DeckStore?

    /// 记着有没有手指按在面板上：自动切页要等手指抬起
    override func sendEvent(_ e: NSEvent) {
        if e.type == .leftMouseDown { store?.fingerDown("mouse") }
        if e.type == .directTouch, !e.touches(matching: .touching, in: nil).isEmpty { store?.fingerDown("touch") }
        super.sendEvent(e)
        // 系统控件按下后自己转圈取走抬起，抬起不经过这里：看刚处理完的事件是不是按下之后的抬起
        let took = NSApp.currentEvent.map { $0.type == .leftMouseUp && $0.timestamp > e.timestamp } ?? false
        if e.type == .leftMouseUp || (e.type == .leftMouseDown && took) { store?.fingerUp("mouse") }
        if e.type == .directTouch, e.touches(matching: .touching, in: nil).isEmpty { store?.fingerUp("touch") }
    }

    /// 下屏没了：抬起不会再来
    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        store?.fingerUp("mouse"); store?.fingerUp("touch")
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    /// 系统会把窗口往菜单栏下面挪，这里要贴满整块屏
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// SwiftUI 按这个值栅格化文字。内容要再放大 zoom 倍，所以报「屏幕倍率 × zoom」：
    /// 1x 屏上 620 点的内容按 2x 画好再放到 1240 像素，一个像素对一个像素；不改的话是先画 1x 再拉伸，字是糊的。
    override var backingScaleFactor: CGFloat { (screenScale ?? super.backingScaleFactor) * zoom }

    /// 贴到 frame 上，内容居中、等比放大。每次都重建内容视图，让文字按新倍率重画；界面状态都在 store 和 nav 里。
    func fit(_ frame: CGRect, store: DeckStore, nav: ThorRoot.Nav) {
        self.store = store
        zoom = Self.zoom(for: frame.size)
        setFrame(frame, display: false)
        let h = DeckHostingView(rootView: Scaled(store: store, nav: nav, zoom: zoom))
        h.sizingOptions = []
        contentView = h
    }

    static func zoom(for size: CGSize) -> CGFloat {
        max(0.1, min(size.width / ThorMetrics.canvas.width, size.height / ThorMetrics.canvas.height))
    }
}

struct Scaled: View {
    let store: DeckStore
    let nav: ThorRoot.Nav
    let zoom: CGFloat
    var body: some View {
        let c = ThorMetrics.canvas
        ThorRoot(store: store, nav: nav)
            .scaleEffect(zoom, anchor: .topLeading)
            .frame(width: c.width * zoom, height: c.height * zoom, alignment: .topLeading)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            .ignoresSafeArea()
    }
}

final class DeckHostingView<C: View>: NSHostingView<C> {
    /// 面板从不是 key window，每一下都是「第一下」
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
