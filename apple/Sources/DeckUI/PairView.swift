import SwiftUI
import DeckCore

struct PairView: View {
    let store: DeckStore
    @Environment(\.motion) private var motion
    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            let layout = wide ? AnyLayout(HStackLayout(spacing: 32)) : AnyLayout(VStackLayout(spacing: 38))
            layout {
                ZStack {
                    ForEach(0..<4) { i in
                        Circle().stroke(Theme.ink.opacity(0.24 - Double(i)*0.05), lineWidth: 1)
                            .padding(CGFloat(i) * 14)
                    }
                    if case .awaitingApproval(let deadline) = store.conn {
                        TimelineView(.periodic(from: .now, by: motion.enabled ? 0.05 : 1)) { t in
                            let remaining = max(0, deadline.timeIntervalSince(t.date))
                            ZStack {
                                Circle().trim(from: 0, to: min(1, remaining/60))
                                    .stroke(Theme.alert, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                                Text(tr("{0} s", "\(Int(ceil(remaining)))")).monospacedDigit().font(.system(size: 30, weight: .semibold))
                                    .contentTransition(.numericText(countsDown: true))
                                    .frame(width: 138, height: 138).glass(Circle())
                            }
                        }
                    } else {
                        Image(systemName: "laptopcomputer.and.iphone").font(.system(size: 58, weight: .light))
                            .frame(width: 138, height: 138).glass(Circle())
                    }
                }.frame(width: 240, height: 240)
                VStack(spacing: 14) {
                    switch store.conn {
                    case .awaitingApproval:
                        Text(tr("Waiting for the Mac")).font(.system(size: 26, weight: .semibold))
                        Text(tr("Click Allow on the Mac to finish pairing."))
                        Button { store.unpair() } label: {
                            Text(tr("Cancel")).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink)
                                .frame(width: 120, height: 44).contentShape(Capsule())
                        }.buttonStyle(.plain).glassButton(Capsule()).padding(.top, 8)
                    case .pairing:
                        Text(tr("Pairing")).font(.system(size: 26, weight: .semibold))
                    default:
                        Text(tr("Connect your Mac")).font(.system(size: 26, weight: .semibold))
                        if case .failed(let reason) = store.conn { Text(reason).foregroundStyle(Theme.alert) }
                        Text(tr("Open PocketDeck on the Mac and\nscan the pairing code with the iPhone camera."))
                            .foregroundStyle(Theme.dim).lineSpacing(5)
                        Label(tr("Both devices must be on the same network"), systemImage: "wifi")
                            .font(.system(size: 15)).foregroundStyle(Theme.dim).padding(.top, 12)
                    }
                }.multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.padding(22)
    }
}
