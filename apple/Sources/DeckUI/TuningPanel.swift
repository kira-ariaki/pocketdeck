import SwiftUI
import DeckCore

struct TuningPanel: View {
    @Bindable var store: DeckStore
    @Environment(\.motion) private var motion
    var body: some View {
        VStack {
            Button {} label: {
                Label(tr("Hold to try"), systemImage: "hand.tap").frame(width: 185, height: 50).contentShape(Capsule())
            }.buttonStyle(.plain).glassButton(Capsule())
            ScrollView {
                VStack(spacing: 14) {
                    slider(tr("Transition time"), $store.motion.springResponse, 0.2...0.6, " s")
                    slider(tr("Press scale"), $store.motion.keyPressScale, 0.9...1, "×")
                    slider(tr("Haptics"), $store.motion.haptics, 0...1)
                    slider(tr("Trail length"), $store.motion.trailLife, 0...1, " s")
                    slider(tr("Trail width"), $store.motion.trailWidth, 6...40, " pt")
                    slider(tr("Trail brightness"), $store.motion.trailAlpha, 0.05...0.8)
                    // 在这块井上划一划，就是触控板上的样子
                    TrackpadPreview(motion: store.motion).frame(height: 150)
                }.disabled(!motion.enabled)
                Button(tr("Reset this level to defaults")) { store.motion = .preset(store.motion.tier) }.padding()
            }
        }.padding().background(.black).navigationTitle(tr("Motion tuning"))
    }
    private func slider(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ suffix: String = "") -> some View {
        VStack(spacing: 0) {
            LabeledContent(name, value: String(format: "%.3f", min(range.upperBound, value.wrappedValue)) + suffix).monospacedDigit()
            Slider(value: value, in: range).accessibilityLabel(name)
        }
    }
}

/// 调参页里的试划区：只画划痕，不发给 Mac
private struct TrackpadPreview: View {
    let motion: MotionSettings
    @State private var trail = TrailModel()
    @State private var down = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        shape.fill(Theme.padFill)
            .overlay(shape.strokeBorder(Theme.line, lineWidth: 0.8))
            .overlay { TrailCanvas(model: trail, width: motion.trailWidth, alpha: motion.trailAlpha).clipShape(shape) }
            .overlay { Text(tr("Swipe here")).font(.system(size: 12)).foregroundStyle(Theme.faint).allowsHitTesting(false) }
            .contentShape(shape)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in if down { trail.move(0, v.location) } else { down = true; trail.down(0, v.location) } }
                .onEnded { _ in down = false; trail.up(0) })
            .onChange(of: motion, initial: true) { _, m in trail.life = m.trailOn ? m.trailLife : 0 }
    }
}
