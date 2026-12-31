import SwiftUI
import DeckCore

struct SysView: View {
    let store: DeckStore
    @Environment(\.motion) private var motion
    private var sys: SysReading? { store.sys }
    private var memory: Double? {
        guard let used = sys?.memUsed, let total = sys?.memTotal, total > 0 else { return nil }
        return used / total
    }
    var body: some View {
        Group {
            if store.monitorOpen { MonitorView(store: store) }
            else {
                #if os(macOS)
                ThorOverview(store: store)
                #else
                overview
                #endif
            }
        }
        .onChange(of: store.conn, initial: true) { _, c in if c == .connected { store.subscribeSys(true); store.subscribeMon(true) } }
        .onDisappear { store.subscribeSys(false); store.subscribeMon(false) }
    }

    /// iPhone 的系统页，原样；Host 给得出监视数据时，读数卡片能点开完整监视
    private var overview: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 680
            let compact = geo.size.height < 410
            let spacing: CGFloat = compact ? 8 : 14
            let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 20)) : AnyLayout(VStackLayout(spacing: spacing))
            let card = wide ? geo.size.height : min(compact ? 150 : 256, geo.size.height * 0.43)
            let controls = wide ? card : geo.size.height - card - spacing
            let button = max(48, min(110, (controls - spacing * 2 - 16) / 3))
            ScrollView {
                layout {
                    VStack(spacing: spacing) {
                        HStack {
                            meter("CPU", sys?.cpu, compact)
                            meter(tr("Memory"), memory, compact)
                            meter(sys?.charging == true ? tr("Charging") : tr("Battery"), sys?.batteryPct.map { $0/100 }, compact)
                        }.frame(maxHeight: .infinity)
                        Divider()
                        HStack {
                            Label(memoryText, systemImage: "memorychip")
                            Spacer()
                            Label(sys?.temp.map { String(format: "%.0f °C", $0) } ?? tr("Temperature") + " —", systemImage: "thermometer.medium")
                        }.font(.system(size: 15)).foregroundStyle(Theme.dim)
                    }.padding(.horizontal, 16).padding(.vertical, compact ? 8 : 18)
                        .frame(maxWidth: .infinity).frame(height: card).tray(26)
                        .overlay(alignment: .topTrailing) {
                            if store.mon != nil {
                                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.dim).padding(12)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { if store.mon != nil { motion.impact(); store.monitorOpen = true } }
                        .accessibilityAction(named: tr("All readings")) { if store.mon != nil { store.monitorOpen = true } }
                    VStack(spacing: spacing) {
                        HStack(spacing: 8) {
                            action("prev_track", "backward.fill", tr("Previous track"))
                            action("play_pause", "playpause.fill", tr("Play or pause"))
                            action("next_track", "forward.fill", tr("Next track"))
                        }.frame(height: button).glassButton(Capsule())
                        HStack(spacing: 10) {
                            HStack(spacing: 0) {
                                action("volume_down", "speaker.minus", tr("Volume down"))
                                action("mute", "speaker.slash", tr("Mute"))
                                action("volume_up", "speaker.plus", tr("Volume up"))
                            }.glassButton(Capsule())
                            HStack(spacing: 0) {
                                action("brightness_down", "sun.min", tr("Dimmer"))
                                action("brightness_up", "sun.max", tr("Brighter"))
                            }.glassButton(Capsule())
                        }.frame(height: button)
                        let shortcuts = wide ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                        shortcuts {
                            action("mission_control", "rectangle.3.group", tr("Mission Control"), true, wide)
                            action("show_desktop", "display", tr("Desktop"), true, wide)
                            action("app_expose", "macwindow.on.rectangle", tr("Windows"), true, wide)
                            action("launchpad", "square.grid.2x2", tr("Launchpad"), true, wide)
                            action("lock_screen", "lock", tr("Lock"), true, wide)
                        }.frame(height: max(wide ? 280 : 64, controls - 2 * (button + spacing)))
                            .glassButton(RoundedRectangle(cornerRadius: 26, style: .continuous))
                    }.buttonStyle(PressStyle()).frame(maxWidth: .infinity)
                }
            }.scrollBounceBehavior(.basedOnSize)
        }
    }
    private var memoryText: String {
        guard let used = sys?.memUsed, let total = sys?.memTotal else { return tr("Memory") + " —" }
        return String(format: "%.1f / %.1f GB", used / 1e9, total / 1e9)
    }
    private func meter(_ title: String, _ value: Double?, _ compact: Bool) -> some View {
        VStack(spacing: compact ? 4 : 8) {
            ZStack {
                Circle().stroke(Theme.line, lineWidth: 7)
                Circle().trim(from: 0, to: min(1, max(0, value ?? 0)))
                    .stroke(Theme.ink, style: StrokeStyle(lineWidth: 7, lineCap: .round)).rotationEffect(.degrees(-90))
                    .animation(motion.enabled ? .smooth(duration: 0.6) : nil, value: value)
                Text(value.map { String(format: "%.0f%%", $0*100) } ?? "—")
                    .contentTransition(.numericText(value: value ?? 0))
                    .animation(motion.enabled ? .smooth(duration: 0.6) : nil, value: value)
                    .font(.system(size: compact ? 17 : 22, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.9)
            }.aspectRatio(1, contentMode: .fit).frame(maxWidth: 128).padding(4)
            Text(title).font(.subheadline).foregroundStyle(Theme.dim)
        }.frame(maxWidth: .infinity)
    }
    private func action(_ op: String, _ symbol: String, _ label: String, _ showLabel: Bool = false, _ row: Bool = false) -> some View {
        Button { motion.impact(); store.invoke(Item(id: op, label: label, icon: nil, action: .system(op: op))) } label: {
            let layout = row ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 5))
            layout {
                Image(systemName: symbol).font(.system(size: 19, weight: .medium)).frame(width: 38, height: 26)
                if showLabel { Text(label).font(.system(size: row ? 15 : 13)) }
                            if row { Spacer() }
            }.padding(.horizontal, row ? 20 : 0).frame(maxWidth: .infinity, maxHeight: .infinity)
        }.accessibilityLabel(label)
    }
}
