import SwiftUI
import DeckCore

/// 键盘页，照搬 duo-app `KeyboardDeck`：一块玻璃托盘，键帽是托盘上的半透明白；宽屏画整块 MacBook 键盘
/// （半高 F 行、双字符键、倒 T 方向键、修饰键小写英文），触控板对齐两个 command 外沿；有 Touch Bar 画面时
/// 像 MacBook Pro 一样顶替 F 行，锁住 fn 切回 F1–F12。窄屏用手机式字母区。
struct KeyboardView: View {
    let store: DeckStore
    let layout: DeckLayout
    let editing: FocusState<Bool>.Binding
    @Environment(\.motion) private var motion
    @State private var expanded = false
    @State private var text = ""
    @State private var symbols = false
    #if os(iOS)
    private static let hasInput = true
    #else
    /// Thor 下屏的面板拿不到键盘焦点（拿了就抢走上屏应用的焦点），输入框没法用
    private static let hasInput = false
    #endif

    private func send() {
        guard !text.isEmpty else { return }
        store.typeText(text)
        // 没连上就不发：DeckCore 把文字退回 unsentText，这里放回输入框（发出后断线没确认的，也从这里回来）
        text = store.takeUnsentText() ?? ""
        editing.wrappedValue = false
    }

    var body: some View {
        let board = KeyboardLayout(layout, symbols: symbols, input: Self.hasInput, globe: store.inputSource != nil)
        VStack(spacing: board.inputGap) {
            if Self.hasInput { input(board) }
            if editing.wrappedValue {
                Color.clear.contentShape(Rectangle()).onTapGesture { editing.wrappedValue = false }
            } else {
                tray(board)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: editing.wrappedValue ? .top : .bottom)
        .onChange(of: editing.wrappedValue) { _, focused in if !focused { expanded = false } }
        .onChange(of: store.unsentText, initial: true) { _, t in
            if t != nil, let back = store.takeUnsentText() { text = back + text }
        }
        // 只有 MacBook 布局有 F 行可顶替；展开/合上手机时布局会变，订阅跟着变
        .task(id: board.mac) { store.subscribeTouchBar(board.mac) }
        .onDisappear { store.subscribeTouchBar(false) }
    }

    /// 整段文字输入：Duo 面板里的回复框（Panels.swift:349-372）—— 可点玻璃圆角框 + 圆形发送键
    @ViewBuilder private func input(_ board: KeyboardLayout) -> some View {
        if layout.short && !expanded && !editing.wrappedValue {
            HStack {
                Spacer(minLength: 0)
                Button { withAnimation(motion.bouncy) { expanded = true } } label: {
                    Label(text.isEmpty ? tr("Type text") : tr("Keep typing"), systemImage: "character.cursor.ibeam")
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink)
                        .padding(.horizontal, 16).frame(height: board.inputHeight)
                        .contentShape(Capsule())
                }.buttonStyle(.plain).glassButton(Capsule())
            }
        } else {
            HStack(alignment: .center, spacing: 8) {
                if editing.wrappedValue {
                    GlassButton(symbol: "keyboard.chevron.compact.down", label: tr("Hide keyboard"), size: board.inputHeight) {
                        editing.wrappedValue = false
                    }
                }
                TextField(tr("Type text"), text: $text, prompt: Text(tr("Type here, then send it to the Mac")).foregroundColor(Theme.dim))
                    .textFieldStyle(.plain).font(.system(size: 15)).foregroundStyle(Theme.ink)
                    .focused(editing).onSubmit(send)
                    .onAppear { if expanded { editing.wrappedValue = true } }
                    .padding(.horizontal, 14).frame(height: board.inputHeight)
                    .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: board.inputHeight / 2, style: .continuous))
                Button(action: send) {
                    Image(systemName: "arrow.up").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(text.isEmpty ? Theme.faint : Color.black)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: board.inputHeight, height: board.inputHeight)
                }
                .buttonStyle(.plain)
                .glassEffect(text.isEmpty ? .regular : .regular.tint(Theme.ink).interactive(), in: Circle())
                .disabled(text.isEmpty).accessibilityLabel(tr("Send"))
            }
            .frame(maxWidth: 680)
            .animation(motion.enabled ? .snappy(duration: 0.25) : nil, value: editing.wrappedValue)
            .animation(motion.enabled ? .snappy(duration: 0.25) : nil, value: text.isEmpty)
        }
    }

    private func tray(_ board: KeyboardLayout) -> some View {
        let fnLocked = (store.mods[.fn] ?? .off) != .off
        let showBar = board.mac && store.touchBarPNG != nil && !fnLocked
        return ZStack(alignment: .topLeading) {
            if let pad = board.pad {
                TrackpadWell(store: store)
                    .frame(width: pad.width, height: pad.height)
                    .offset(x: pad.minX, y: pad.minY)
            }
            if showBar, let bar = board.touchBar {
                TouchBarStrip(store: store)
                    .frame(width: bar.width, height: bar.height)
                    .offset(x: bar.minX, y: bar.minY)
                    .transition(.opacity)
            }
            ForEach(board.rows.indices, id: \.self) { i in
                if !(showBar && i == 0) {
                    ForEach(board.rows[i].indices, id: \.self) { j in
                        let cap = board.rows[i][j]
                        KeyCap(store: store, name: cap.name, mac: board.mac, trailing: cap.trailing,
                               height: cap.frame.height, symbols: $symbols)
                            .frame(width: cap.frame.width, height: cap.frame.height)
                            .offset(x: cap.frame.minX, y: cap.frame.minY)
                    }
                }
            }
        }
        .frame(width: board.tray.width, height: board.tray.height, alignment: .topLeading)
        .animation(motion.enabled ? .snappy(duration: 0.2) : nil, value: showBar)
        .tray()
    }
}

/// Mac 的 Touch Bar：Host 发来的 2170×60 画面，按宽度铺满 F 行；点哪儿就把画面像素坐标发回去。
/// 照搬 duo-app `TouchBarStrip`（KeyboardDeck.swift:104-145）：按下那一块微亮，手指知道按到了；
/// 划过的地方留划痕（同触控板，粗细按条高缩小）。
struct TouchBarStrip: View {
    let store: DeckStore
    @Environment(\.motion) private var motion
    @State private var touch: CGPoint?
    @State private var trail = TrailModel()

    var body: some View {
        GeometryReader { geo in
            let iw: CGFloat = 2170, ih: CGFloat = 60
            let s = min(geo.size.width / iw, geo.size.height / ih)
            let w = iw * s, h = ih * s
            let x0 = (geo.size.width - w) / 2, y0 = (geo.size.height - h) / 2
            ZStack(alignment: .topLeading) {
                if let img = pngImage(store.touchBarPNG) {
                    img.resizable().interpolation(.high)
                        .frame(width: w, height: h)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .offset(x: x0, y: y0)
                }
                if let t = touch, !motion.trailOn {
                    Circle().fill(Color.white.opacity(0.18)).frame(width: geo.size.height * 1.4, height: geo.size.height * 1.4)
                        .position(t).allowsHitTesting(false)
                }
                TrailCanvas(model: trail, width: min(motion.trailWidth, geo.size.height * 0.7), alpha: motion.trailAlpha)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    let first = touch == nil
                    touch = v.location
                    if first { motion.impact(); trail.down(0, v.location) } else { trail.move(0, v.location) }
                    store.touchBar(x: (v.location.x - x0) / s, y: (v.location.y - y0) / s, down: true)
                }
                .onEnded { v in
                    touch = nil
                    trail.up(0)
                    store.touchBar(x: (v.location.x - x0) / s, y: (v.location.y - y0) / s, down: false)
                })
        }
        .onChange(of: motion, initial: true) { _, m in trail.life = m.trailOn ? m.trailLife : 0 }
        .accessibilityElement().accessibilityLabel("Touch Bar")
    }
}

enum Legends {
    /// 按键上滑出的符号。数字和标点键是它们的 Shift 字符；字母键给的是字母页上没有的那些
    static func flick(_ name: String) -> String? { shifted[name] ?? letters[name] }
    static let letters = Dictionary(uniqueKeysWithValues: zip("qwertyuiopasdfghjklzxcvbnm", "`=[];:\\|<>@#$&*()'\"_-,./?!").map { (String($0), String($1)) })
    static let shifted = Dictionary(uniqueKeysWithValues: zip("`1234567890-=[]\\;',./", "~!@#$%^&*()_+{}|:\"<>?").map { (String($0), String($1)) })
    /// MacBook 键帽上的小写英文（Duo KeyboardDeck.swift:27-29）
    static let words = ["esc": "esc", "tab": "tab", "delete": "delete", "enter": "return", "shift": "shift",
                        "ctrl": "control", "opt": "option", "cmd": "command", "fn": "fn"]
    /// 放不下整词时换成 MacBook 键帽上的符号（Duo KeyboardDeck.swift:224-225）
    /// ↩ 后面带 U+FE0E：不加的话 iOS 把它画成蓝色 emoji
    static let symbol = ["ctrl": "⌃", "opt": "⌥", "cmd": "⌘", "shift": "⇧", "delete": "⌫", "enter": "\u{21A9}\u{FE0E}", "tab": "⇥",
                         "esc": "esc", "fn": "fn"]
    static let arrows = ["up": "▲", "left": "◀", "right": "▶", "down": "▼"]
    static var other: [String: String] { ["forward_delete": "⌦", "pageup": "⇞", "pagedown": "⇟", "home": "↖", "end": "↘", "space": tr("space")] }
}

/// 键帽，照搬 Duo `KeyCap`（KeyboardDeck.swift:167-253）：上亮下暗的一小块凸起玻璃，按下整块变亮、缩到 0.96。
/// 修饰键点一下锁一次、快速点两下常锁（DeckCore 管），锁住时跟按下一样亮。
private struct KeyCap: View {
    let store: DeckStore
    let name: String
    let mac: Bool
    var trailing = false
    let height: Double
    @Binding var symbols: Bool
    @Environment(\.motion) private var motion
    @State private var down = false
    @State private var flicked = false
    #if os(iOS)
    /// iPhone 上按下就发，不为上滑多等
    private var symbol: String? { nil }
    #else
    private var symbol: String? { mac && name.first?.isLetter == true ? nil : Legends.flick(name) }
    #endif
    /// 上滑这么多点算出符号（约 1.9 mm）
    static let flickDistance: CGFloat = 16
    @GestureState private var touching = false
    private var mod: Mod? { Mod(rawValue: name) }
    private var state: ModState { mod.flatMap { store.mods[$0] } ?? .off }
    private var lit: Bool { down || state != .off }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        shape
            .fill(lit ? AnyShapeStyle(Theme.keyFillDown)
                      : AnyShapeStyle(LinearGradient(colors: [Color.white.opacity(0.17), Color.white.opacity(0.1)], startPoint: .top, endPoint: .bottom)))
            .overlay(shape.strokeBorder(LinearGradient(colors: [Theme.keyHighlight, Theme.keyRim, Color.black.opacity(0.25)],
                                                       startPoint: .top, endPoint: .bottom), lineWidth: 0.8))
            // 常锁：底边一道暗金细线（暗金只报状态）
            .overlay(alignment: .bottom) {
                if state == .lock { Capsule().fill(Theme.accent).frame(height: 2).padding(.horizontal, 6).padding(.bottom, 3) }
            }
            .shadow(color: .black.opacity(0.5), radius: 0, y: 1)
            .scaleEffect(down && motion.enabled ? motion.keyPressScale : 1)
            .animation(motion.keyAnim, value: down)
            .animation(motion.keyAnim, value: state)
            .overlay { label }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($touching) { _, active, _ in active = true }
                .onChanged { v in
                    press()
                    let t = v.translation
                    if symbol != nil, down, !flicked, t.height < -Self.flickDistance, -t.height > abs(t.width) {
                        flicked = store.flickUp(name)
                        if flicked { motion.impact(.light) }
                    }
                }.onEnded { _ in release() })
            .onChange(of: touching) { _, active in if !active { release() } }
            .onDisappear { release() }
            .accessibilityElement(children: .ignore).accessibilityLabel(name == "globe" ? tr("Switch input source, now {0}", store.inputSource?.name ?? "") : name).accessibilityAddTraits(.isButton)
            .accessibilityAction { press(); release() }
    }

    private func press() {
        guard !down else { return }
        down = true
        motion.impact()
        if let mod { store.tapMod(mod) }
        else if name == "globe" { store.nextInputSource() }
        else if let symbol { store.flickDown(name, symbol: symbol) }
        else if name != "toggle" { store.keyDown(name) }
    }
    private func release() {
        guard down else { return }
        down = false
        if name == "toggle" { symbols.toggle() }
        else if flicked { flicked = false }
        else if mod == nil, name != "globe" { store.keyUp(name) }
    }

    @ViewBuilder private var label: some View {
        let ink = Theme.ink
        if flicked, let symbol {
            Text(symbol).font(.system(size: min(24, height * 0.6), weight: .medium)).foregroundStyle(ink)
        } else if name == "globe" {
            VStack(spacing: 1) {
                Image(systemName: "globe").font(.system(size: min(18, height * 0.36)))
                Text(store.inputSource?.short ?? "").font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize()
            }.foregroundStyle(ink)
        } else if name == "toggle" {
            Text(symbols ? "ABC" : "#+=").font(.system(size: 13)).foregroundStyle(ink)
        } else if let upper = Legends.shifted[name] {
            // 两行字按键高缩放：矮键固定字号会把上下两行顶出键帽（Duo KeyboardDeck.swift:232-240）
            let shift = (store.mods[.shift] ?? .off) != .off
            VStack(spacing: 0) {
                Text(upper).font(.system(size: min(10, height * 0.27))).foregroundStyle(ink.opacity(shift ? 1 : 0.62))
                Text(name).font(.system(size: min(mac ? 12 : 16, height * 0.32))).foregroundStyle(ink.opacity(shift ? 0.62 : 1))
            }
        } else if name.count == 1 {
            Text(name.uppercased()).font(.system(size: mac ? 14 : min(20, height * 0.46))).foregroundStyle(ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topTrailing) {
                    if let symbol { Text(symbol).font(.system(size: 12)).foregroundStyle(ink.opacity(0.72)).padding(.trailing, 6).padding(.top, 2) }
                }
        } else if let a = Legends.arrows[name] {
            Text(a).font(.system(size: 9.5)).foregroundStyle(ink.opacity(0.72))
        } else if name.first == "f", name.dropFirst().allSatisfy(\.isNumber) {
            Text(name.uppercased()).font(.system(size: 9.5)).foregroundStyle(ink.opacity(0.72))
        } else if let word = Legends.words[name] {
            // 修饰键：小号小写英文，左半边贴左下、右半边贴右下；放不下换符号，不出省略号
            ViewThatFits(in: .horizontal) {
                Text(mac ? word : (Legends.symbol[name] ?? word)).lineLimit(1).fixedSize()
                Text(Legends.symbol[name] ?? word).lineLimit(1).fixedSize()
            }
            .font(.system(size: mac ? 9.5 : 15)).foregroundStyle(ink.opacity(0.72))
            .padding(.horizontal, 5).padding(.vertical, 3)
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: mac ? (trailing ? .bottomTrailing : .bottomLeading) : .center)
        } else if name != "space" || !mac {
            Text(Legends.other[name] ?? name).font(.system(size: 13)).foregroundStyle(ink.opacity(0.72))
        }
    }
}
