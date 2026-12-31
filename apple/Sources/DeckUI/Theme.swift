import SwiftUI
import DeckCore
#if os(iOS)
import UIKit
#endif

/// 照搬 duo-app `DuoCortex/Theme.swift`：纯黑底 + 暖白字；暗金只报状态（掉线、没授权、被别人占着）。
/// 浮在上面的东西一律用系统 Liquid Glass，不自己画毛玻璃；能点的玻璃用 `.interactive()`，按下由系统鼓起来。
enum Theme {
    static let bg = Color.black
    static let ink = Color(red: 0.847, green: 0.824, blue: 0.776)    // #D8D2C6
    static let dim = Color(red: 0.557, green: 0.533, blue: 0.494)    // #8E887E
    static let faint = Color(red: 0.36, green: 0.35, blue: 0.33)
    static let accent = Color(red: 0.659, green: 0.529, blue: 0.310) // #A8874F 暗金：只报状态
    static var alert: Color { accent }
    /// 监视页的读数超限才用色，其余都是暖白
    static let warn = Color(red: 0.90, green: 0.68, blue: 0.32)
    static let critical = Color(red: 1.0, green: 0.45, blue: 0.38)
    static let line = Color.white.opacity(0.07)

    // 玻璃上的东西：不画实色块，用半透明白让玻璃透出来（Duo Theme.swift:13-21）
    static let keyFillDown = Color.white.opacity(0.3)
    static let keyRim = Color.white.opacity(0.06)
    static let keyHighlight = Color.white.opacity(0.3)
    static let padFill = Color.black.opacity(0.22)   // 触控板是托盘上一口内凹的井，比托盘暗
    static let selection = Color.white.opacity(0.13)

    /// 玻璃边缘光：黑底上系统玻璃的高光很弱，补一道上亮下暗的细边（Duo Theme.swift:32）
    static let glassEdge = LinearGradient(colors: [Color.white.opacity(0.22), Color.white.opacity(0.05), Color.white.opacity(0.1)],
                                          startPoint: .top, endPoint: .bottom)
    static var edge: LinearGradient { glassEdge }
    static let trayRadius: CGFloat = 22
}

extension View {
    /// 键盘托盘 / 面板：一块浮起的玻璃，压一点烟色（Duo KeyboardDeck.swift:71-72）
    func tray(_ radius: CGFloat = Theme.trayRadius) -> some View {
        glassEffect(.regular.tint(Color.black.opacity(0.25)), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Theme.glassEdge, lineWidth: 0.7).allowsHitTesting(false))
    }
    /// 不可点的玻璃（读数卡片）
    func glass<S: InsettableShape>(_ shape: S) -> some View {
        glassEffect(.regular, in: shape)
            .overlay { shape.strokeBorder(Theme.glassEdge, lineWidth: 0.7).allowsHitTesting(false) }
    }
    /// 可点的玻璃：按下系统鼓起来、松手回弹（Duo Panels.swift:63、160、229）
    func glassButton<S: InsettableShape>(_ shape: S, tint: Color? = nil) -> some View {
        glassEffect(tint.map { Glass.regular.tint($0).interactive() } ?? .regular.interactive(), in: shape)
            .overlay { shape.strokeBorder(Theme.glassEdge, lineWidth: 0.7).allowsHitTesting(false) }
    }
}

extension EnvironmentValues {
    @Entry var motion = MotionSettings()
}

extension MotionSettings {
    var enabled: Bool { tier != .off }
    /// 页签、面板、出现消失。Duo 全用 `.bouncy(duration: 0.38–0.45)`（Panels.swift:57、72、94；RootView.swift:103）
    var bouncy: Animation? {
        switch tier {
        case .off: nil
        case .calm: .smooth(duration: springResponse)
        case .bold: .bouncy(duration: springResponse)
        case .wild: .bouncy(duration: springResponse, extraBounce: 0.15)
        }
    }
    /// 按键按下/抬起：Duo KeyboardDeck.swift:216 `.snappy(duration: 0.12)`
    var keyAnim: Animation? { enabled ? .snappy(duration: 0.12) : nil }

    enum Feel { case soft, light, medium }
    /// 触感：键帽 soft 0.5（Duo KeyboardDeck.swift:188），拖动开始 light、长按右键 medium（Mirror.swift:1067、1082）
    @MainActor func impact(_ feel: Feel = .soft) {
        #if os(iOS)
        guard haptics > 0 else { return }
        let style: UIImpactFeedbackGenerator.FeedbackStyle = switch feel { case .soft: .soft; case .light: .light; case .medium: .medium }
        UIImpactFeedbackGenerator(style: style).impactOccurred(intensity: haptics)
        #endif
    }
}

/// 不带玻璃的按钮（列表行、面板条目里的文字按钮）：按下微暗微缩，跟键帽同一个节奏
struct PressStyle: ButtonStyle {
    @Environment(\.motion) private var motion
    func makeBody(configuration c: Configuration) -> some View {
        c.label.contentShape(Rectangle())
            .opacity(c.isPressed ? 0.72 : 1)
            .scaleEffect(c.isPressed && motion.enabled ? motion.keyPressScale : 1)
            .animation(motion.keyAnim, value: c.isPressed)
    }
}

/// 圆形玻璃按钮，照搬 Duo `RoundGlassButton`（Panels.swift:216-233）
struct GlassButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 40
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size * 0.38, weight: .medium))
                .foregroundStyle(Theme.ink)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassButton(Circle())
        .accessibilityLabel(label)
    }
}

/// PNG → SwiftUI Image（iOS / macOS 两个壳共用）
func pngImage(_ data: Data?) -> Image? {
    guard let data else { return nil }
    #if os(iOS)
    return UIImage(data: data).map { Image(uiImage: $0) }
    #else
    return NSImage(data: data).map { Image(nsImage: $0) }
    #endif
}
