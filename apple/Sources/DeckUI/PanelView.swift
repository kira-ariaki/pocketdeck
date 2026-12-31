import SwiftUI
import DeckCore

/// 快捷面板，照 duo-app `CortexPanel`（Panels.swift:236-258）：一块浮起的圆角玻璃，压一层烟色，列表上下沿淡出。
/// 格子是可点玻璃（`.interactive()`，按下系统鼓起来）。前台应用换了：整块面板按应用 id 淡入淡出
/// （Duo RootView.swift:143-146 `.id(t).transition(.opacity)`），不飞、不糊。
struct PanelView: View {
    let store: DeckStore
    @Environment(\.motion) private var motion
    private var bundle: String { store.context?.bundleID ?? "" }
    private var current: AppEntry? { store.apps.running.first { $0.id == bundle } }

    var body: some View {
        GeometryReader { geo in
            let short = geo.size.height < 400
            VStack(spacing: short ? 8 : 12) {
                header(short)
                if !store.strip.isEmpty { strip(short, width: geo.size.width) }
                GeometryReader { area in
                    if let deck = store.deck, !deck.items.isEmpty {
                        grid(deck, area.size)
                    } else {
                        Text(tr("No shortcuts for this app")).font(.system(size: 14)).foregroundStyle(Theme.dim)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .padding(short ? 10 : 14)
            .id(bundle)
            .transition(.opacity)
        }
        .animation(motion.bouncy, value: bundle)
        .tray(26)
    }

    private func header(_ short: Bool) -> some View {
        HStack(spacing: 10) {
            AppGlyph(app: current, bundle: bundle, size: short ? 28 : 34)
            Text(store.deck?.title ?? store.context?.name ?? tr("Shortcuts"))
                .font(.system(size: short ? 17 : 20, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
            Spacer()
        }
        .contentShape(Rectangle())
        #if DEBUG
        .onTapGesture { store.demoSwitchContext() }
        #endif
    }

    /// 应用区一排：同 Duo 页签胶囊的写法，一枚可点玻璃胶囊里横排文字按钮
    private func strip(_ short: Bool, width: CGFloat) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 2) {
                ForEach(store.strip) { item in
                    Button { motion.impact(); store.invoke(item) } label: {
                        HStack(spacing: 5) {
                            if item.icon != nil { icon(item).font(.system(size: 13, weight: .medium)) }
                            Text(item.label).font(.system(size: 14, weight: .medium)).lineLimit(1)
                        }
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 12)
                        .frame(minWidth: max(56, (width - 40) / CGFloat(store.strip.count) - 2))
                        .frame(height: 34)
                        .contentShape(Capsule())
                    }.buttonStyle(PressStyle())
                }
            }.padding(3)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollEdgeEffectStyle(.soft, for: .horizontal)   // 放不下时两端淡出（Duo Compute.swift:152）
        .glassEffect(.regular.interactive(), in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.glassEdge, lineWidth: 0.7).allowsHitTesting(false))
        .frame(height: 40)
    }

    private func grid(_ deck: Deck, _ size: CGSize) -> some View {
        let cols = max(1, min(Int((size.width + 8) / 88), deck.cols))
        let rows = max(1, max(deck.rows, (deck.items.count + cols - 1) / cols))
        let h = max(60, (size.height + 8) / Double(rows) - 8)
        return ScrollView {
            GlassEffectContainer(spacing: 8) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: cols), spacing: 8) {
                    ForEach(deck.items) { item in
                        Button { motion.impact(); store.invoke(item) } label: {
                            VStack(spacing: h < 80 ? 4 : 8) {
                                icon(item).font(.system(size: max(20, min(28, h * 0.26)), weight: .medium))
                                Text(item.label).font(.system(size: 14, weight: .medium))
                                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                            }
                            .foregroundStyle(Theme.ink)
                            .frame(maxWidth: .infinity).frame(minHeight: h)
                            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .glassButton(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(alignment: .topTrailing) { if store.busy.contains(item.id) { ProgressView().controlSize(.mini).padding(8) } }
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollEdgeEffectStyle(.soft, for: .vertical)
    }

    @ViewBuilder private func icon(_ item: Item) -> some View {
        if let symbol = Self.symbols[item.icon ?? ""] { Image(systemName: symbol) }
        else { Text(String(item.label.prefix(1))) }
    }

    static let symbols = [
        "app-window":"macwindow", "arrow-left":"arrow.left", "arrow-right":"arrow.right",
        "arrow-right-to-line":"arrow.right.to.line", "arrow-up":"arrow.up", "arrow-up-to-line":"arrow.up.to.line",
        "chevron-left":"chevron.left", "chevron-right":"chevron.right", "clipboard":"clipboard",
        "command":"command", "copy":"doc.on.doc", "corner-down-left":"return", "download":"arrow.down.circle",
        "eraser":"eraser", "eye":"eye", "file-search":"doc.text.magnifyingglass", "files":"doc.on.doc",
        "folder-plus":"folder.badge.plus", "git-branch":"arrow.triangle.branch", "history":"clock.arrow.circlepath",
        "house":"house", "info":"info.circle", "lock":"lock", "message-square":"message", "monitor":"display",
        "panel-left":"sidebar.left", "play":"play", "plus":"plus", "rotate-cw":"arrow.clockwise", "save":"square.and.arrow.down",
        "scan":"viewfinder", "search":"magnifyingglass", "square-terminal":"terminal", "trash-2":"trash",
        "undo-2":"arrow.uturn.backward", "volume-1":"speaker.wave.1", "volume-2":"speaker.wave.2",
        "x":"xmark", "zoom-in":"plus.magnifyingglass", "zoom-out":"minus.magnifyingglass"
    ]
}
