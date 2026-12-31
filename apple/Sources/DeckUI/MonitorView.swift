// SPDX-License-Identifier: BSD-2-Clause-Patent
// Copyright (c) 2026, UniXNU contributors.
// Labels, thresholds and card contents derived from ThorControl d2b7c6b, Sources/Thor/ThorMonitorView.swift. See NOTICE and LICENSES/.
// Changed for PocketDeck, 2026-12: new layout, drawing and theme; reads the `mon` message.
import SwiftUI
import DeckCore

/// 完整监视页：系统页签里点读数卡片进来。显示哪些项、「估计 / 请求」的叫法和超限阈值参考 ThorControl 的硬件总览（见 NOTICE），
/// 画法是 DeckUI 自己的：暖白单色，只有超限才上色。没有来源的卡片不画，名字列在「暂无数据源」。
enum MonFont {
    /// 下屏 620 点宽是 75 mm，1 点约 0.12 mm。12 点约 1.45 mm，再小看不清（10 个设计单位 = 1.5 mm）
    static let small: CGFloat = 12
    static let body: CGFloat = 14
    static let title: CGFloat = 15
    static let value: CGFloat = 18
}

enum MonLevel: Equatable {
    case normal, warn, critical
    var color: Color { switch self { case .normal: Theme.ink; case .warn: Theme.warn; case .critical: Theme.critical } }
    static func of(_ v: Double?, _ warn: Double, _ critical: Double) -> MonLevel {
        guard let v else { return .normal }
        return v >= critical ? .critical : (v >= warn ? .warn : .normal)
    }
    static func heat(_ c: Double?) -> MonLevel { of(c, 70, 85) }
    static func battery(_ b: MonReading.Battery?) -> MonLevel {
        guard let b, b.charging != true else { return .normal }
        return b.pct <= 10 ? .critical : (b.pct <= 20 ? .warn : .normal)
    }
    /// P90 比一帧的时间长多少。下屏的界面平时就是两帧画一次，所以到 2.5 倍才提醒
    static func pace(_ p: MonReading.Pace) -> MonLevel { of(p.p90, 2.5 * 1000 / max(p.hz ?? 60, 1), 4.2 * 1000 / max(p.hz ?? 60, 1)) }
    static func thermal(_ t: Int?) -> MonLevel { of(t.map(Double.init), 2, 3) }
}

enum MonText {
    static let clusters = ["cpu0-2", "cpu3-6", "cpu7"]
    static var temps: [String: String] { ["cpu0-2": "cpu0-2", "cpu3-6": "cpu3-6", "cpu7": "cpu7", "cpuss": tr("Shared"), "gpu": "GPU", "modem": tr("Modem")] }
    static var items: [String: String] { ["temps": tr("Temperature"), "fan": tr("Fan"), "fan_rpm": tr("Fan speed"), "fan_duty": tr("Fan duty"), "throttle": tr("Throttle level"), "cpu_clock": tr("CPU clock"),
                        "gpu_busy": tr("GPU load"), "gpu_clock": tr("GPU clock"), "pace_top": tr("Top screen pacing"), "pace_bottom": tr("Bottom screen pacing"), "battery": tr("Battery"),
                        "bat_voltage": tr("Battery voltage"), "bat_current": tr("Battery current"), "bat_temp": tr("Battery temperature"), "power": tr("System power")] }
    /// 换行只在名字之间
    static func names(_ l: [String]) -> String { l.map { (items[$0] ?? $0).map(String.init).joined(separator: "\u{2060}") }.joined(separator: tr(", ")) }
    static func pct(_ f: Double) -> String { String(format: "%.0f%%", f * 100) }
    static func gb(_ b: Double) -> String { String(format: "%.1f", b / 1_073_741_824) }
    static func rate(_ b: Double) -> String { b >= 1_048_576 ? String(format: "%.1f MB/s", b / 1_048_576) : String(format: "%.0f KB/s", b / 1024) }
    static func thermal(_ t: Int) -> String { [tr("Normal"), tr("Elevated"), tr("Serious"), tr("Critical")][min(max(t, 0), 3)] }
    static func basis(_ b: String?) -> String? { b == "battery" ? tr("from battery discharge") : (b == "usb" ? tr("from USB input") : nil) }
    static func charge(_ b: MonReading.Battery) -> String {
        b.charging == true ? tr("Charging") : (b.external == true ? tr("Plugged in") : (b.external == false ? tr("On battery") : tr("Charge")))
    }
    static func ms(_ v: Double?) -> String { v.map { String(format: $0 < 100 ? "%.1f" : "%.0f", $0) } ?? "—" }
}

struct MonitorView: View {
    let store: DeckStore
    /// 放得下两栏的最小宽度
    static let twoColumns: CGFloat = 500
    static let header: CGFloat = 44
    private let gap: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: gap) {
                HStack(spacing: 4) {
                    Button { store.monitorOpen = false } label: {
                        Label(tr("System"), systemImage: "chevron.left").font(.system(size: 16, weight: .medium))
                            .padding(.horizontal, 10).frame(minWidth: 88, minHeight: Self.header, alignment: .leading)
                    }.buttonStyle(PressStyle()).accessibilityLabel(tr("Back to System")).probe("back")
                    Spacer()
                    Text(tr("Hardware monitor")).font(.system(size: 17, weight: .semibold))
                    Spacer()
                    Text(tr("Last {0} s", "\(max(store.monHistory.count, 1))")).font(.system(size: MonFont.small)).monospacedDigit().foregroundStyle(Theme.dim)
                        .frame(minWidth: 88, alignment: .trailing).padding(.trailing, 10)
                }.frame(height: Self.header)
                if let m = store.mon {
                    // 正常一屏放得下；缺项混着出现、窄屏时才滚
                    ScrollView { cards(m, geo.size.width).probe("content") }.scrollBounceBehavior(.basedOnSize).probe("viewport")
                } else {
                    Spacer()
                    Text(tr("Waiting for readings")).font(.system(size: MonFont.title)).foregroundStyle(Theme.dim)
                    Spacer()
                }
            }
        }
    }

    @ViewBuilder private func cards(_ m: MonReading, _ width: CGFloat) -> some View {
        if width >= Self.twoColumns {
            HStack(alignment: .top, spacing: gap) {
                VStack(spacing: gap) { cpu(m); memory(m); net(m) }.frame(width: (width - gap) / 2)
                VStack(spacing: gap) { thermal(m); pace(m); battery(m); missing(m) }.frame(width: (width - gap) / 2)
            }
        } else {
            VStack(spacing: gap) { cpu(m); thermal(m); pace(m); memory(m); battery(m); net(m); missing(m) }
        }
    }

    // MARK: 卡片

    private func cpu(_ m: MonReading) -> some View {
        card("cpu", "CPU", m.cpu.map(MonText.pct) ?? "—", MonLevel.of(m.cpu, 0.85, 0.95)) {
            HStack(alignment: .bottom, spacing: m.cores.count > 12 ? 2 : 5) {
                ForEach(m.cores) { c in
                    VStack(spacing: 3) {
                        if m.cores.count <= 12 {
                            Text(c.load.map { String(format: "%.0f", $0 * 100) } ?? (c.reserved ? tr("Reserved") : "—"))
                                .font(.system(size: MonFont.small)).monospacedDigit().foregroundStyle(Theme.dim).fixedSize()
                        }
                        ZStack(alignment: .bottom) {
                            if c.reserved {
                                RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.faint, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                            } else {
                                RoundedRectangle(cornerRadius: 4).fill(Theme.line)
                                if let l = c.load { RoundedRectangle(cornerRadius: 4).fill(Theme.ink).frame(height: max(2, 48 * min(max(l, 0), 1))) }
                            }
                        }.frame(height: 48)
                        if m.cores.count <= 12 { Text("\(c.id)").font(.system(size: MonFont.small)).monospacedDigit().foregroundStyle(Theme.dim) }
                    }.frame(maxWidth: .infinity).probe("core-\(c.id)")
                }
            }
            if let clocks = m.clocks {
                ForEach(Array(clocks.prefix(3).enumerated()), id: \.offset) { i, c in
                    row(MonText.clusters[i], "\(mhz(c.mhz)) / \(mhz(c.voteMHz)) MHz")
                }
                Text(tr("Clock: actual / requested")).font(.system(size: MonFont.small)).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, alignment: .leading)
            }
            if m.gpuBusy != nil || m.gpuMHz != nil {
                Divider().overlay(Theme.line)
                if let b = m.gpuBusy { row(tr("GPU load (est.)"), MonText.pct(b), .of(b, 0.85, 0.95)) }
                if let f = m.gpuMHz { row(tr("GPU clock (requested)"), String(format: "%.0f MHz", f)) }
            }
        }
    }

    private func memory(_ m: MonReading) -> some View {
        Group {
            if let mem = m.memory {
                let f = mem.used / mem.total
                card("memory", tr("Memory"), "\(MonText.gb(mem.used)) / \(MonText.gb(mem.total)) GB", .of(f, 0.85, 0.95)) {
                    bar(f, .of(f, 0.85, 0.95))
                    HStack {
                        if let c = mem.compressed { Text(tr("Compressed {0} GB", MonText.gb(c))) }
                        Spacer()
                        if let s = mem.swap { Text(tr("Swap {0} GB", MonText.gb(s))) }
                    }.font(.system(size: MonFont.small)).monospacedDigit().foregroundStyle(Theme.dim)
                }
            }
        }
    }

    private func net(_ m: MonReading) -> some View {
        Group {
            if let n = m.net {
                let rx = store.monHistory.map { $0.net?.rx }, tx = store.monHistory.map { $0.net?.tx }
                let peak = max((rx + tx).compactMap { $0 }.max() ?? 0, 10_240)
                card("net", tr("Network"), n.interfaces.joined(separator: " "), valueSize: MonFont.small) {
                    MonLines(lines: [(rx, 1), (tx, 0.45)], top: peak).frame(height: 30)
                    HStack {
                        Text("↓ \(MonText.rate(n.rx))").foregroundStyle(Theme.ink)
                        Spacer()
                        Text("↑ \(MonText.rate(n.tx))").foregroundStyle(Theme.dim)
                    }.font(.system(size: MonFont.body)).monospacedDigit()
                }
            }
        }
    }

    private func thermal(_ m: MonReading) -> some View {
        Group {
            if m.thermal != nil || !m.temps.isEmpty || m.fan != nil || m.throttle != nil {
                card("thermal", m.temps.isEmpty && m.fan == nil ? tr("Thermal state") : tr("Temperature and fan"), m.hottest.map { String(format: "%.0f°C", $0.celsius) } ?? "", .heat(m.hottest?.celsius)) {
                    if !m.temps.isEmpty {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible())], spacing: 4) {
                            ForEach(m.temps) { t in row(MonText.temps[t.id] ?? t.id, String(format: "%.0f°", t.celsius), .heat(t.celsius)) }
                        }
                        Divider().overlay(Theme.line)
                    }
                    if let t = m.thermal { row(tr("macOS thermal pressure"), MonText.thermal(t), .thermal(t)) }
                    if let t = m.throttle { row(tr("Throttle level"), "\(t) / 4", .of(Double(t), 2, 3)) }
                    if let f = m.fan {
                        if f.neverStarted { row(tr("Fan"), tr("Failed to start"), .critical) }
                        let v = [f.rpm.map { String(format: "%.0f rpm", $0) }, f.duty.map { String(format: "%.0f%%", $0) }].compactMap { $0 }
                        if !v.isEmpty { row(f.neverStarted ? tr("Fan readings") : tr("Fan"), v.joined(separator: " · ")) }
                    }
                }
            }
        }
    }

    private func pace(_ m: MonReading) -> some View {
        Group {
            if m.top != nil || m.bottom != nil {
                card("pace", tr("Frame pacing"), tr("ms"), valueSize: MonFont.small) {
                    if let p = m.top { paceRow(tr("Top"), p, store.monHistory.map(\.top)) }
                    if let p = m.bottom { paceRow(tr("Bottom"), p, store.monHistory.map(\.bottom)) }
                }
            }
        }
    }
    private func paceRow(_ name: String, _ p: MonReading.Pace, _ past: [MonReading.Pace?]) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 6) {
                Text(name).font(.system(size: MonFont.body, weight: .medium))
                if let hz = p.hz { Text(String(format: "%.0f Hz", hz)).font(.system(size: MonFont.small)).foregroundStyle(Theme.dim) }
                Spacer()
                Text(p.still ? tr("Still") : p.fps.map { String(format: "%.0f fps", $0) } ?? "—")
                    .font(.system(size: MonFont.body, weight: .medium)).monospacedDigit().foregroundStyle(p.still ? Theme.dim : Theme.ink)
            }
            if !p.still {
                HStack(spacing: 0) {
                    figure("P50", MonText.ms(p.p50)); Spacer()
                    figure("P90", MonText.ms(p.p90), .pace(p)); Spacer()
                    figure(tr("Max"), MonText.ms(p.max))
                }
            }
            MonBars(points: past.map { q in q.flatMap { q in q.p90.flatMap { a in q.max.map { (a, $0) } } } }, target: 1000 / max(p.hz ?? 60, 1))
                .frame(height: 22)
        }.probe("pace-\(name)")
    }
    private func figure(_ k: String, _ v: String, _ l: MonLevel = .normal) -> some View {
        HStack(spacing: 4) { Text(k).foregroundStyle(Theme.dim); Text(v).foregroundStyle(l.color) }.font(.system(size: MonFont.small)).monospacedDigit().lineLimit(1).fixedSize()
    }

    private func battery(_ m: MonReading) -> some View {
        Group {
            if m.battery != nil || m.power != nil {
                card("battery", m.battery == nil ? tr("Power") : tr("Battery"), m.battery.map { String(format: "%.0f%%", $0.pct) } ?? "", .battery(m.battery)) {
                    if let b = m.battery {
                        row(MonText.charge(b), [b.mV.map { String(format: "%.2f V", $0 / 1000) }, b.mA.map { String(format: "%+.2f A", $0 / 1000) },
                                                b.temp.map { String(format: "%.0f°", $0) }].compactMap { $0 }.joined(separator: " · "), .heat(b.temp.map { $0 + 25 }))
                    }
                    if let p = m.power {
                        row(tr("System power (est.)"), tr("about {0} W", String(format: "%.1f", p.watts)))
                        if let b = MonText.basis(p.basis) { Text(b).font(.system(size: MonFont.small)).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, alignment: .leading) }
                    }
                }
            }
        }
    }

    private func missing(_ m: MonReading) -> some View {
        Group {
            if !m.missing.isEmpty || !m.pending.isEmpty || m.refused {
                card("missing", tr("No data source"), "") {
                    VStack(alignment: .leading, spacing: 4) {
                        if !m.missing.isEmpty { Text(MonText.names(m.missing)) }
                        if !m.pending.isEmpty { Text(tr("Sampling: {0}", MonText.names(m.pending))) }
                        if m.refused { Text(tr("Unknown kernel telemetry version. Update PocketDeck")).foregroundStyle(Theme.warn) }
                    }.font(.system(size: MonFont.body)).foregroundStyle(Theme.dim).frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: 零件

    private func mhz(_ v: Double?) -> String { v.map { String(format: "%.0f", $0) } ?? "—" }

    private func card<C: View>(_ id: String, _ title: String, _ value: String, _ level: MonLevel = .normal, valueSize: CGFloat = MonFont.value,
                               @ViewBuilder _ content: () -> C) -> some View {
        VStack(spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: MonFont.title, weight: .semibold))
                Spacer(minLength: 6)
                Text(value).font(.system(size: valueSize, weight: valueSize == MonFont.value ? .semibold : .regular)).monospacedDigit()
                    .foregroundStyle(valueSize == MonFont.value ? level.color : Theme.dim).lineLimit(1)
            }
            content()
        }
        .padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: .infinity)
        .tray(16)
        .probe("card-\(id)")
    }
    private func row(_ k: String, _ v: String, _ level: MonLevel = .normal) -> some View {
        HStack(spacing: 4) {
            Text(k).foregroundStyle(Theme.dim).lineLimit(1).fixedSize()
            Spacer(minLength: 2)
            Text(v).fontWeight(.medium).monospacedDigit().foregroundStyle(level.color).lineLimit(1).fixedSize()
        }.font(.system(size: MonFont.body)).probe("row-\(k)")
    }
    private func bar(_ f: Double, _ level: MonLevel) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line)
                Capsule().fill(level.color).frame(width: max(6, g.size.width * min(max(f, 0), 1)))
            }
        }.frame(height: 6)
    }
}

/// 同一刻度上的几条线，右边是现在。没有读数的地方断开。
struct MonLines: View {
    let lines: [([Double?], Double)]
    let top: Double
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(x: 0, y: size.height - 0.5, width: size.width, height: 0.5)), with: .color(Theme.faint))
            let n = DeckStore.monHistoryMax, dx = size.width / CGFloat(n - 1)
            for (values, alpha) in lines {
                var line = Path(), pen = false
                for (i, v) in values.enumerated() {
                    guard let v else { pen = false; continue }
                    let p = CGPoint(x: CGFloat(n - values.count + i) * dx, y: size.height - 1 - min(max(v / top, 0), 1) * (size.height - 2))
                    if pen { line.addLine(to: p) } else { line.move(to: p); pen = true }
                }
                ctx.stroke(line, with: .color(Theme.ink.opacity(alpha)), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
        }
    }
}

/// 每秒一柱：实色到 P90，浅色到最长。虚线是一帧的时间。超出刻度的柱顶到头，顶上换成警告色。
struct MonBars: View {
    let points: [(Double, Double)?]
    let target: Double
    /// 刻度到四帧
    static func height(_ ms: Double, target: Double, _ h: CGFloat) -> CGFloat { CGFloat(min(max(ms / (target * 4), 0), 1)) * h }
    var body: some View {
        Canvas { ctx, size in
            let n = DeckStore.monHistoryMax, slot = size.width / CGFloat(n), w = slot * 0.7
            ctx.fill(Path(CGRect(x: 0, y: size.height - 0.5, width: size.width, height: 0.5)), with: .color(Theme.faint))
            for (i, p) in points.enumerated() {
                guard let (p90, longest) = p else { continue }
                let x = CGFloat(n - points.count + i) * slot
                let a = Self.height(p90, target: target, size.height), b = Self.height(longest, target: target, size.height)
                ctx.fill(Path(CGRect(x: x, y: size.height - b, width: w, height: b)), with: .color(Theme.ink.opacity(0.35)))
                ctx.fill(Path(CGRect(x: x, y: size.height - a, width: w, height: a)), with: .color(Theme.ink))
                if longest > target * 4 { ctx.fill(Path(CGRect(x: x, y: 0, width: w, height: 3)), with: .color(Theme.warn)) }
            }
            let y = size.height - Self.height(target, target: target, size.height)
            ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) },
                       with: .color(Theme.dim), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
        }
    }
}
