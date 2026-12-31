#if os(macOS)
import SwiftUI
import DeckCore

/// Thor 下屏的系统页（546×528 点）：上面一张读数卡片，点开是完整监视；下面是原来的媒体、音量、亮度和五个快捷。
struct ThorOverview: View {
    let store: DeckStore
    @Environment(\.motion) private var motion
    private let gap: CGFloat = 10
    static let summary: CGFloat = 206

    private var mon: MonReading? { store.mon }
    private var cpu: Double? { mon?.cpu ?? store.sys?.cpu }
    private var memory: Double? {
        if let m = mon?.memory { return m.used / m.total }
        guard let u = store.sys?.memUsed, let t = store.sys?.memTotal, t > 0 else { return nil }
        return u / t
    }

    var body: some View {
        VStack(spacing: gap) {
            Button { motion.impact(); store.monitorOpen = true } label: { summary }
                .buttonStyle(PressStyle()).disabled(mon == nil).accessibilityLabel(tr("All readings"))
                .frame(height: Self.summary).tray(26).probe("summary")
            if let mode = store.perf {
                HStack(spacing: 6) {
                    ForEach(PerfMode.allCases, id: \.self) { m in
                        Button { motion.impact(); store.setPerf(m) } label: {
                            Label(m.title, systemImage: m.symbol).font(.system(size: 16, weight: .medium))
                                .foregroundStyle(m == mode ? Theme.ink : Theme.dim)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(m == mode ? Theme.selection : .clear, in: Capsule())
                                .contentShape(Capsule())
                        }.accessibilityLabel(tr("{0} mode", m.title)).accessibilityAddTraits(m == mode ? .isSelected : [])
                    }
                }.padding(5).frame(maxHeight: .infinity).glass(Capsule()).probe("perf")
            }
            HStack(spacing: 8) {
                action("prev_track", "backward.fill", tr("Previous track"))
                action("play_pause", "playpause.fill", tr("Play or pause"))
                action("next_track", "forward.fill", tr("Next track"))
            }.frame(maxHeight: .infinity).glassButton(Capsule()).probe("media")
            HStack(spacing: gap) {
                if let v = mon?.volume {
                    HStack(spacing: 4) {
                        Button { send("mute", tr("Mute")) } label: {
                            Image(systemName: v.muted == true ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.system(size: 18, weight: .medium))
                                .frame(width: 52).frame(maxHeight: .infinity)
                        }.accessibilityLabel(v.muted == true ? tr("Unmute") : tr("Mute"))
                        VolumeSlider(store: store, level: v.level, muted: v.muted == true)
                    }.padding(.trailing, 14).frame(maxWidth: .infinity, maxHeight: .infinity).glass(Capsule()).probe("volume")
                } else if mon == nil {
                    // 老 Host 不给音量：还是三个键
                    HStack(spacing: 0) {
                        action("volume_down", "speaker.minus", tr("Volume down"))
                        action("mute", "speaker.slash", tr("Mute"))
                        action("volume_up", "speaker.plus", tr("Volume up"))
                    }.frame(maxWidth: .infinity).glassButton(Capsule()).probe("volume")
                }
                HStack(spacing: 0) {
                    action("brightness_down", "sun.min", tr("Dimmer"))
                    action("brightness_up", "sun.max", tr("Brighter"))
                }.frame(maxWidth: mon != nil && mon?.volume == nil ? .infinity : 180).glassButton(Capsule()).probe("brightness")
            }.frame(maxHeight: .infinity)
            HStack(spacing: 0) {
                action("mission_control", "rectangle.3.group", tr("Mission Control"), true)
                action("show_desktop", "display", tr("Desktop"), true)
                action("app_expose", "macwindow.on.rectangle", tr("Windows"), true)
                action("launchpad", "square.grid.2x2", tr("Launchpad"), true)
                action("lock_screen", "lock", tr("Lock"), true)
            }.frame(maxHeight: .infinity).glassButton(RoundedRectangle(cornerRadius: 26, style: .continuous)).probe("shortcuts")
        }.buttonStyle(PressStyle())
    }

    private var summary: some View {
        VStack(spacing: 8) {
            HStack(spacing: 0) {
                ring("CPU", cpu, cpu.map(MonText.pct), .of(cpu, 0.85, 0.95))
                ring(tr("Memory"), memory, memory.map(MonText.pct), .of(memory, 0.85, 0.95))
                if let t = mon?.hottest { ring(tr("Hottest"), t.celsius / 110, String(format: "%.0f°", t.celsius), .heat(t.celsius)) }
                if let b = mon?.battery { ring(MonText.charge(b), b.pct / 100, String(format: "%.0f%%", b.pct), .battery(b)) }
                else if let p = store.sys?.batteryPct, mon == nil { ring(store.sys?.charging == true ? tr("Charging") : tr("Battery"), p / 100, String(format: "%.0f%%", p), .normal) }
            }
            Divider().overlay(Theme.line)
            HStack(spacing: 14) {
                ForEach(facts, id: \.0) { f in
                    HStack(spacing: 5) { Text(f.0).foregroundStyle(Theme.dim); Text(f.1).foregroundStyle(f.2.color).monospacedDigit() }.fixedSize()
                }
                Spacer(minLength: 0)
                if mon != nil { HStack(spacing: 3) { Text(tr("All")); Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)) }.fixedSize() }
            }.font(.system(size: 14, weight: .medium)).lineLimit(1).frame(height: 24).probe("facts")
        }.padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 圆环下面一行，最多三项
    private var facts: [(String, String, MonLevel)] {
        var o: [(String, String, MonLevel)] = []
        if let f = mon?.fan {
            if f.neverStarted { o.append((tr("Fan"), tr("Failed to start"), .critical)) }
            else if let r = f.rpm { o.append((tr("Fan"), String(format: "%.0f rpm", r), .normal)) }
            else if let d = f.duty { o.append((tr("Fan"), String(format: "%.0f%%", d), .normal)) }
        }
        if let g = mon?.gpuBusy { o.append((tr("GPU est."), MonText.pct(g), .of(g, 0.85, 0.95))) }
        if let p = mon?.power { o.append((tr("Power est."), String(format: "%.1f W", p.watts), .normal)) }
        if o.isEmpty, let m = mon?.memory { o.append((tr("Memory used"), "\(MonText.gb(m.used)) / \(MonText.gb(m.total)) GB", .normal)) }
        if o.count < 3, let t = mon?.thermal { o.append((tr("Thermal"), MonText.thermal(t), .thermal(t))) }
        return o
    }

    private func ring(_ title: String, _ value: Double?, _ text: String?, _ level: MonLevel) -> some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(Theme.line, lineWidth: 7)
                if let value {
                    Circle().trim(from: 0, to: min(1, max(0, value))).stroke(level.color, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                        .rotationEffect(.degrees(-90)).animation(motion.enabled ? .smooth(duration: 0.6) : nil, value: value)
                }
                Text(text ?? "—").font(.system(size: 21, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(level.color)
            }.aspectRatio(1, contentMode: .fit).frame(maxWidth: 100, maxHeight: 100)
            Text(title).font(.system(size: 14)).foregroundStyle(Theme.dim).lineLimit(1).fixedSize()
        }.frame(maxWidth: .infinity).probe("ring-\(title)")
    }

    private func send(_ op: String, _ label: String) { motion.impact(); store.invoke(Item(id: op, label: label, icon: nil, action: .system(op: op))) }
    private func action(_ op: String, _ symbol: String, _ label: String, _ showLabel: Bool = false) -> some View {
        Button { send(op, label) } label: {
            VStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 20, weight: .medium)).frame(width: 38, height: 26)
                if showLabel { Text(label).font(.system(size: 13)) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.accessibilityLabel(label)
    }
}

private extension PerfMode {
    var title: String { switch self { case .quiet: tr("Quiet"); case .balanced: tr("Balanced"); case .performance: tr("Performance") } }
    var symbol: String { switch self { case .quiet: "moon"; case .balanced: "dial.medium"; case .performance: "bolt" } }
}

/// 音量条。整块高度都能按，手指在哪值就在哪。松手后 1.5 秒内仍显示自己的值，免得被路上的旧读数拉回去。
struct VolumeSlider: View {
    let store: DeckStore
    let level: Double
    let muted: Bool
    @State private var drag: Double?
    @State private var hold: Task<Void, Never>?

    static func value(_ x: CGFloat, _ width: CGFloat) -> Double { width > 0 ? min(max(Double(x / width), 0), 1) : 0 }

    var body: some View {
        GeometryReader { g in
            let v = drag ?? level
            HStack(spacing: 10) {
                GeometryReader { bar in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.12))
                        Capsule().fill(muted ? Theme.faint : Theme.ink).frame(width: max(12, bar.size.width * v))
                    }
                    .frame(height: 12).frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { e in
                            hold?.cancel()
                            let x = Self.value(e.location.x, bar.size.width)
                            drag = x; store.setVolume(x, final: false)
                        }
                        .onEnded { e in
                            let x = Self.value(e.location.x, bar.size.width)
                            drag = x; store.setVolume(x, final: true)
                            hold = Task { try? await Task.sleep(for: .seconds(1.5)); if !Task.isCancelled { drag = nil } }
                        })
                }
                Text(MonText.pct(v)).font(.system(size: 15, weight: .medium)).monospacedDigit().foregroundStyle(muted ? Theme.dim : Theme.ink)
                    .frame(width: 46, alignment: .trailing)
            }.frame(height: g.size.height)
        }
        .onDisappear { hold?.cancel() }
        .accessibilityElement().accessibilityLabel(tr("Volume")).accessibilityValue(MonText.pct(level))
        .accessibilityAdjustableAction { d in store.setVolume(level + (d == .increment ? 0.05 : -0.05), final: true) }
    }
}
#endif
