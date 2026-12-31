#if os(macOS)
import SwiftUI
import DeckCore

/// Thor 下屏的尺寸。固定按 620×540 排，壳再整体放大到屏幕大小（1240×1080 时正好 2 倍）。
public enum ThorMetrics {
    public static let canvas = CGSize(width: 620, height: 540)
    static let margin = DeckLayout.margin
    static let rail: CGFloat = 56
    /// 侧栏里一格的点按区
    static let tab = CGSize(width: 52, height: 58)
    /// 侧栏右边留给页面的尺寸（页面自己再留 6pt）
    static let page = CGSize(width: canvas.width - rail - margin, height: canvas.height)
}

/// 下屏的根视图。无边框面板没有系统工具栏，页签和连接状态自己画一条侧栏；
/// 页面内容跟 iPhone 用同一套。设置页在页面区域里换页显示，不开 sheet、不要焦点。
public struct ThorRoot: View {
    @Observable @MainActor public final class Nav {
        public var settings = false
        public nonisolated init() {}
    }
    let store: DeckStore
    let nav: Nav
    public init(store: DeckStore, nav: Nav = Nav()) { self.store = store; self.nav = nav }
    @Environment(\.accessibilityReduceMotion) private var reduce
    @FocusState private var editing: Bool

    private var motion: MotionSettings { reduce ? .preset(.calm) : store.motion }
    private var offline: Bool { store.conn != .connected }

    public var body: some View {
        ZStack {
            Theme.bg
            if store.needsPairing {
                WaitingView().transition(.opacity)
            } else {
                HStack(spacing: 0) {
                    rail.padding(.leading, ThorMetrics.margin).padding(.vertical, ThorMetrics.margin)
                    page.frame(width: ThorMetrics.page.width, height: ThorMetrics.page.height)
                }.transition(.opacity)
            }
        }
        .frame(width: ThorMetrics.canvas.width, height: ThorMetrics.canvas.height)
        .animation(motion.bouncy, value: store.needsPairing)
        .overlay(alignment: .bottom) { NoticeBar(store: store) }
        .environment(\.motion, motion)
        .environment(\.appearsActive, true)     // 面板从不是 key window，别画成失焦的灰
        .foregroundStyle(Theme.ink).tint(Theme.ink)
        .preferredColorScheme(.dark)
        .scrollIndicators(.hidden, axes: [.vertical, .horizontal])
        .transaction { if !motion.enabled { $0.animation = nil; $0.disablesAnimations = true } }
    }

    private var rail: some View {
        VStack(spacing: 2) {
            ForEach(Page.allCases, id: \.self) { p in
                let on = store.page == p && !nav.settings
                Button { select(p) } label: {
                    VStack(spacing: 4) {
                        Image(systemName: p.icon).font(.system(size: 18, weight: .medium)).frame(height: 22)
                        Text(p.title).font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(on ? Theme.ink : Theme.dim)
                    .frame(width: ThorMetrics.tab.width, height: ThorMetrics.tab.height)
                    .background(on ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(p.title).accessibilityAddTraits(on ? .isSelected : [])
            }
            Spacer(minLength: 0)
            if store.showsDemoData {
                Text(tr("Demo")).font(.system(size: 12, weight: .semibold)).foregroundStyle(.black)
                    .padding(.horizontal, 7).padding(.vertical, 3).background(Theme.warn, in: Capsule())
            }
            if let pad = store.pad {
                Button { store.setPad(desktop: !pad.desktop) } label: {
                    VStack(spacing: 4) {
                        Image(systemName: pad.desktop ? "cursorarrow" : "gamecontroller").font(.system(size: 18, weight: .medium)).frame(height: 22)
                        Text(pad.desktop ? tr("Pad: Mac") : tr("Pad: game")).font(.system(size: 9, weight: .medium)).lineLimit(1).fixedSize()
                    }
                    .foregroundStyle(pad.desktop ? Theme.ink : Theme.dim)
                    .frame(width: ThorMetrics.tab.width, height: ThorMetrics.tab.height)
                    .background(pad.desktop ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel(pad.desktop ? tr("The gamepad controls the Mac. Tap to give it to games") : tr("Games use the gamepad. Tap to control the Mac"))
            }
            ConnPulse(store: store) { store.releaseAll(); nav.settings.toggle() }
                .background(nav.settings ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .padding(.vertical, 4)
        .frame(width: ThorMetrics.rail).frame(maxHeight: .infinity)
        .tray()
    }

    private func select(_ p: Page) {
        store.monitorOpen = false     // 再点一次「系统」回到总览
        guard store.page != p || nav.settings else { return }
        store.releaseAll()
        nav.settings = false
        store.page = p
    }

    @ViewBuilder private var page: some View {
        let layout = DeckLayout(size: ThorMetrics.page)
        if nav.settings {
            SettingsView(store: store, close: { nav.settings = false })
                .padding(layout.margin)
        } else {
            Group {
                switch store.page {
                case .trackpad: TrackpadView(store: store)
                case .keyboard: KeyboardView(store: store, layout: layout, editing: $editing)
                case .panel: PanelView(store: store)
                case .apps: AppsView(store: store)
                case .system: SysView(store: store)
                }
            }
            .frame(width: layout.page.width, height: layout.page.height)
            .padding(layout.margin)
            .opacity(offline ? 0.45 : 1)
            .allowsHitTesting(!offline)
            .animation(motion.bouncy, value: offline)
            .overlay(alignment: .top) { WarningChip(store: store) }
        }
    }
}

/// Host 没起来，或者凭据刚失效还没领到新的
private struct WaitingView: View {
    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "laptopcomputer").font(.system(size: 44, weight: .light))
                .frame(width: 112, height: 112).glass(Circle())
            Text(tr("Waiting for PocketDeck Host")).font(.system(size: 22, weight: .semibold))
            Text(tr("Connects by itself once the Host is running")).font(.system(size: 14)).foregroundStyle(Theme.dim)
        }
    }
}
#endif
