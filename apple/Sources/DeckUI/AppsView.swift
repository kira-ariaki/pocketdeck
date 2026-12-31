import SwiftUI
import DeckCore

struct AppsView: View {
    let store: DeckStore
    @Environment(\.motion) private var motion
    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width >= 640 || (geo.size.height < 400 && geo.size.width >= 470)
            let layout = landscape ? AnyLayout(HStackLayout(alignment: .top, spacing: 16)) : AnyLayout(VStackLayout(spacing: 20))
            ScrollView {
                layout {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(tr("Favorites")).font(.system(size: 17, weight: .semibold)).padding(.leading, 5)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 6)], spacing: 10) {
                            ForEach(store.apps.favorites) { app in
                                Button { motion.impact(); store.launch(app) } label: {
                                    VStack(spacing: 7) {
                                        AppGlyph(app: app, size: 46)
                                        Text(app.name).font(.system(size: 13)).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                                        Circle().fill(app.running ? Theme.dim : .clear).frame(width: 4, height: 4)
                                    }.frame(maxWidth: .infinity).padding(.vertical, 8)
                                    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .overlay(alignment: .topTrailing) { if store.busy.contains("app:" + app.bundleID) { ProgressView().controlSize(.mini).padding(8) } }
                            }
                        }
                        if store.apps.favorites.isEmpty { Text(tr("No favorites yet")).foregroundStyle(Theme.dim) }
                    }
                    .frame(maxWidth: .infinity, minHeight: landscape ? geo.size.height - 24 : nil, alignment: .topLeading)
                    .padding(10).tray(26)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(tr("Running")).font(.system(size: 17, weight: .semibold)).padding(.leading, 5).padding(.bottom, 6)
                        ForEach(store.apps.running) { app in
                            Button {
                                motion.impact()
                                store.invoke(Item(id: app.id, label: app.name, icon: nil,
                                                  action: .activate(bundleID: app.bundleID, pid: app.pid)))
                            } label: {
                                HStack(spacing: 8) {
                                    AppGlyph(app: app, size: 40)
                                    Text(app.name).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                    if app.active { Text(tr("Current")).font(.system(size: 12)).fixedSize().foregroundStyle(Theme.dim) }
                                    else { Image(systemName: "arrow.up.right").foregroundStyle(Theme.dim) }
                                }.padding(.horizontal, 13).frame(minHeight: 52)
                                    // Duo RowSelection（Theme.swift:38-50）：选中一块圆角浅底
                                    .background(app.active ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                    .contentShape(Rectangle())
                            }.buttonStyle(PressStyle())
                        }
                        if store.apps.running.isEmpty { Text(tr("No running apps")).foregroundStyle(Theme.dim) }
                    }.frame(maxWidth: .infinity, minHeight: landscape ? geo.size.height - 24 : nil, alignment: .topLeading)
                    .padding(10).tray(26)
                }.padding(.horizontal, 2).padding(.vertical, 2)
                .animation(motion.bouncy, value: store.apps)
            }.scrollBounceBehavior(.basedOnSize).scrollEdgeEffectStyle(.soft, for: .vertical)
        }
    }
}

struct AppGlyph: View {
    let app: AppEntry?
    var bundle: String = ""
    let size: Double
    private var symbol: String {
        switch app?.bundleID ?? bundle {
        case "com.apple.Terminal": "terminal"
        case "com.apple.Safari": "safari"
        case "com.microsoft.VSCode": "chevron.left.forwardslash.chevron.right"
        case "com.apple.finder": "folder"
        case "com.apple.Music": "music.note"
        default: "app.dashed"
        }
    }
    private var image: Image? {
        guard let data = app?.iconPNG else { return nil }
        #if os(iOS)
        return UIImage(data: data).map { Image(uiImage: $0) }
        #else
        return NSImage(data: data).map { Image(nsImage: $0) }
        #endif
    }
    var body: some View {
        Group {
            if let image { image.resizable().scaledToFit() }
            else {
                let shape = RoundedRectangle(cornerRadius: size * 0.27)
                Image(systemName: symbol).font(.system(size: size * 0.52, weight: .medium))
                    .frame(width: size, height: size)
                    .background(.linearGradient(colors: [.white.opacity(0.15), .white.opacity(0.04)],
                                                startPoint: .topLeading, endPoint: .bottomTrailing), in: shape)
                    .overlay { shape.strokeBorder(Theme.edge, lineWidth: 0.7) }
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}
