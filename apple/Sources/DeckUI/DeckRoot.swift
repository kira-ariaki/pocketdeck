import SwiftUI
import DeckCore

/// 根视图，骨架照 duo-app `CortexShell.swift`：系统 TabView（`.sidebarAdaptable`）+ 每页一个 NavigationStack，
/// 动作放 `.toolbar`。在 iPhone Duo 上系统会把页签、工具栏、状态栏一起挪进侧边竖条（外屏两种拿法、内屏横拿），
/// 内屏竖拿回到横条。自己画页签条系统不认，竖条里就只剩时间。
/// 竖条里放自己的东西照 CortexShell `SyncPulse` / `Chrome`：连接状态（点 + 两个字）、前台应用、掉线时的重连、设置。
public struct DeckRoot: View {
    let store: DeckStore
    public init(store: DeckStore) { self.store = store }
    @Environment(\.accessibilityReduceMotion) private var reduce
    @FocusState private var editing: Bool
    @State private var settings = false
    /// 系统把栏放到侧边竖条了（ConnPulse 读 toolbarVerticalEdge 回报）。这时导航栏在顶上空占的那一条不要
    @State private var barVertical = false
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var hsc
    #endif

    private var motion: MotionSettings { reduce ? .preset(.calm) : store.motion }
    private var pairing: Bool { store.needsPairing }
    private var offline: Bool { store.conn != .connected }

    public var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            if pairing {
                PairView(store: store)
                    .transition(.scale(scale: 0.94).combined(with: .opacity))
            } else {
                TabView(selection: Binding(get: { store.page }, set: select)) {
                    ForEach(Page.allCases, id: \.self) { p in
                        Tab(p.title, systemImage: p.icon, value: p) { tabPage(p) }
                    }
                }
                .tabViewStyle(.sidebarAdaptable)
                .transition(.opacity)
            }
        }
        .animation(motion.bouncy, value: pairing)
        .onChange(of: store.conn) { _, new in
            if new != .connected { editing = false }
            if case .unpaired = new { settings = false }
        }
        .overlay(alignment: .bottom) { noticeBar }
        .sheet(isPresented: $settings) { SettingsView(store: store) }
        .environment(\.motion, motion)
        .foregroundStyle(Theme.ink).tint(Theme.ink)
        .preferredColorScheme(.dark)
        .scrollIndicators(.hidden, axes: [.vertical, .horizontal])
        .transaction { if !motion.enabled { $0.animation = nil; $0.disablesAnimations = true } }
    }

    private func select(_ page: Page) {
        store.monitorOpen = false
        guard store.page != page else { return }
        store.releaseAll()
        editing = false
        store.page = page
    }

    /// 一页：内容占满系统让出来的区域，四周 6pt。标题摘掉（Duo SplitPage 同款），导航栏只剩工具栏项。
    private func tabPage(_ p: Page) -> some View {
        NavigationStack {
            GeometryReader { geo in
                let layout = DeckLayout(size: geo.size)
                content(p, layout)
                    .frame(width: layout.page.width, height: layout.page.height)
                    .padding(layout.margin)
                    .opacity(offline ? 0.45 : 1)
                    .allowsHitTesting(!offline)
                    .animation(motion.bouncy, value: offline)
                    .overlay(alignment: .top) { if !(p == .keyboard && editing) { warningChip } }
                    #if DEBUG
                    .onChange(of: geo.size, initial: true) { _, s in LayoutLog.write(p.rawValue, s) }
                    #endif
            }
            // 竖条模式：时间/电量/页签都在侧边，顶上没东西要躲，照 Duo SplitPage（TabBar.swift:141-153）只留 18pt
            .safeAreaPadding(.top, barVertical ? 12 : 0)
            .ignoresSafeArea(.container, edges: barVertical ? .top : [])
            .background(Theme.bg)
            .toolbar(removing: .title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { chrome }
        }
    }

    @ViewBuilder private func content(_ p: Page, _ layout: DeckLayout) -> some View {
        switch p {
        case .trackpad: TrackpadView(store: store)
        case .keyboard: KeyboardView(store: store, layout: layout, editing: $editing)
        case .panel: PanelView(store: store)
        case .apps: AppsView(store: store)
        case .system: SysView(store: store)
        }
    }

    /// 每页工具栏，照 Duo `Chrome` + `PulseBar`：状态类项标 `.verticalPreferred` 才进竖条，`.high` 让它最后才溢出
    @ToolbarContentBuilder private var chrome: some ToolbarContent {
        #if os(iOS)
        ToolbarItem(placement: .primaryAction) { ConnPulse(store: store, open: openSettings) { barVertical = $0 } }
            .axisBehavior(.verticalPreferred)
            .visibilityPriority(.high)
        // 外屏竖条短：5 个页签 + 连接状态 + 「…」已经放满（试过 .prefersToolbarItems，系统会把 5 个页签折成一颗按钮，更难用），
        // 前台应用只在内屏放
        if hsc == .regular {
            ToolbarItem(placement: .primaryAction) { FrontApp(store: store) { select(.panel) } }
                .axisBehavior(.verticalPreferred)
                .visibilityPriority(.low)
        }
        #else
        ToolbarItem(placement: .primaryAction) { ConnPulse(store: store, open: openSettings) }
        ToolbarItem(placement: .primaryAction) { FrontApp(store: store) { select(.panel) } }
        #endif
        if offline {
            ToolbarItem(placement: .primaryAction) {
                Button(action: store.retryNow) { Label(tr("Retry"), systemImage: "arrow.clockwise") }
            }
        }
    }

    private func openSettings() { store.releaseAll(); settings = true }

    /// 短提示（动作失败、文字没送到）：底部一条，几秒后 DeckCore 自己清掉
    private var noticeBar: some View { NoticeBar(store: store) }

    /// 警告（重新连接中、没授权辅助功能、别的设备在控制、断开原因）：内容区顶上一枚不挡点击的玻璃胶囊，
    /// 竖条里的连接状态只有两个字，横条里一行也会被截，整句放这里
    private var warningChip: some View { WarningChip(store: store) }
}

extension DeckStore {
    /// 还没有可用的配对：iPhone 显示配对页，Thor 显示等 Host
    var needsPairing: Bool {
        switch conn {
        case .unpaired, .pairing, .awaitingApproval: true
        case .failed: pairedHostName == nil
        default: false
        }
    }
    /// 要整句说出来的状态：竖条里只放得下两个字（「重连」「授权」），原因放内容区顶上的胶囊
    var warning: String? {
        switch conn {
        case .reconnecting: return tr("Reconnecting")
        case .failed(let reason): return reason
        case .connecting: return tr("Connecting")
        default:
            if !axGranted { return tr("Accessibility is not allowed on the Mac") }
            if lease.byOther { return tr("Another device is in control") }
            return nil
        }
    }
}

/// 版面检查用：把一块视图的位置报上去（测试和截图读，界面不用）
struct LayoutProbe: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) { value.merge(nextValue()) { $1 } }
}
extension View {
    func probe(_ id: String) -> some View {
        background(GeometryReader { g in Color.clear.preference(key: LayoutProbe.self, value: [id: g.frame(in: .global)]) })
    }
}

struct NoticeBar: View {
    let store: DeckStore
    var body: some View {
        if let n = store.notice, !store.needsPairing {
            Text(n.text).font(.system(size: 13, weight: .medium))
                .foregroundStyle(n.isError ? Theme.accent : Theme.ink)
                .multilineTextAlignment(.center).lineLimit(3)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .glass(Capsule()).padding(.horizontal, 24).padding(.bottom, 14)
                .transition(.opacity).allowsHitTesting(false)
                .accessibilityAddTraits(.updatesFrequently)
        }
    }

}

struct WarningChip: View {
    let store: DeckStore
    var body: some View {
        if let w = store.warning {
            Text(w).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.accent)
                .multilineTextAlignment(.center).lineLimit(2)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .glass(Capsule()).padding(.top, 10).padding(.horizontal, 16)
                .allowsHitTesting(false).transition(.opacity)
        }
    }
}

/// 竖条里的连接状态，照 Duo `SyncPulse`（CortexShell.swift:271-308）：竖条只有一指宽，点 + 两个字竖排；横条里横排。
/// 绿 = 连着且能控制；灰 = 正在连；暗金 = 断了 / Mac 没授权 / 被别的设备占着（暗金只报状态）。
/// 点它打开设置（设置第一栏就是连接）。外屏竖条放不下单独的设置键：
/// 5 个页签 + 状态 + 「…」菜单时状态被挤进「…」里，看不见了（模拟器外屏横拿实测）。
struct ConnPulse: View {
    let store: DeckStore
    var open: () -> Void = {}
    var onVertical: (Bool) -> Void = { _ in }
    #if os(iOS)
    @Environment(\.toolbarVerticalEdge) private var edge
    private var vertical: Bool { edge != nil }
    #else
    private var vertical: Bool { true }     // Thor 的侧栏是竖的
    #endif

    var body: some View {
        let (word, tint, long) = state
        Button(action: open) {
            if vertical {
                VStack(spacing: 3) {
                    Circle().fill(tint).frame(width: 6, height: 6)
                    Text(word).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).fixedSize()
                }
                .frame(width: 34)
                #if os(macOS)
                .frame(width: ThorMetrics.tab.width, height: ThorMetrics.tab.height)
                #endif
            } else {
                HStack(spacing: 5) {
                    Circle().fill(tint).frame(width: 6, height: 6)
                    Text(long).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(.horizontal, 4)
            }
        }
        .buttonStyle(PressStyle())
        .contentTransition(.opacity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tr("{0}, open Settings", long))
        .accessibilityAddTraits(.isButton)
        .onChange(of: vertical, initial: true) { _, v in onVertical(v) }
    }

    private var state: (String, Color, String) {
        let mac = store.host?.name ?? store.pairedHostName ?? "Mac"
        switch store.conn {
        case .connected:
            if !store.axGranted { return (tr("Grant"), Theme.accent, tr("Accessibility is not allowed on the Mac")) }
            if store.lease.byOther { return (tr("In use"), Theme.accent, tr("Another device is in control")) }
            return (tr("Online"), .green, tr("Connected to {0}", mac))
        case .connecting: return (tr("Joining"), Theme.dim, tr("Connecting"))
        case .reconnecting: return (tr("Retry"), Theme.dim, tr("Reconnecting"))
        case .failed(let reason): return (tr("Offline"), Theme.accent, reason)
        default: return (tr("Offline"), Theme.accent, tr("Not connected"))
        }
    }
}

/// 竖条里的前台应用：Mac 上当前在前面的那个应用的图标，点了去它的快捷面板。没拿到前台应用时不占位。
struct FrontApp: View {
    let store: DeckStore
    let open: () -> Void
    var body: some View {
        if let ctx = store.context {
            Button(action: open) {
                AppGlyph(app: store.apps.running.first { $0.id == ctx.bundleID }, bundle: ctx.bundleID, size: 26)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel(tr("Shortcuts for {0}", ctx.name))
            .contentTransition(.opacity)
        }
    }
}

extension Page {
    var icon: String {
        switch self {
        case .trackpad: "rectangle.and.hand.point.up.left"
        case .keyboard: "keyboard"
        case .panel: "square.grid.3x3"
        case .apps: "square.stack.3d.up"
        case .system: "gauge.with.dots.needle.33percent"
        }
    }
    var title: String {
        switch self {
        case .trackpad: tr("Trackpad")
        case .keyboard: tr("Keyboard")
        case .panel: tr("Panel")
        case .apps: tr("Apps")
        case .system: tr("System")
        }
    }
}

#if DEBUG
/// 截图核尺寸用：demo 模式下把每页拿到的尺寸追加到 Documents/layout.log（simctl get_app_container 读）
enum LayoutLog {
    static func write(_ tag: String, _ s: CGSize) {
        guard ProcessInfo.processInfo.environment["PD_DEMO"] == "1",
              let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = dir.appendingPathComponent("layout.log")
        let line = Data("\(tag) \(String(format: "%.1f", s.width))x\(String(format: "%.1f", s.height))\n".utf8)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line); try? h.close() }
        else { try? line.write(to: url) }
    }
}
#endif
