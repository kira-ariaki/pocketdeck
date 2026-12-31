import AppKit
import DeckCore
import DeckUI

/// 截图：真面板放在所有屏幕之外，用假数据逐页截。不连 Host，不出现在屏上。
@MainActor
public enum Shots {
    /// 截自己进程的窗口，不需要录屏权限。SDK 26 把这个函数标成不可用，符号还在，动态取。
    private typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    private static let capture: Capture? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage")
        .map { unsafeBitCast($0, to: Capture.self) }

    /// nominal：一个点出一个像素，等于 1x 屏上看到的；否则按本机屏幕的 2x 出
    static func image(of w: NSWindow, nominal: Bool) -> CGImage? {
        let onlyThis: UInt32 = 8, ignoreFraming: UInt32 = 1, best: UInt32 = 8, nominalRes: UInt32 = 16
        return capture?(.null, onlyThis, UInt32(w.windowNumber), ignoreFraming | (nominal ? nominalRes : best))?.takeRetainedValue()
    }

    static func panel(zoom: CGFloat, screenScale: CGFloat?, store: DeckStore, nav: ThorRoot.Nav) -> DeckPanel {
        let c = ThorMetrics.canvas
        let left = (NSScreen.screens.map(\.frame.minX).min() ?? 0) - c.width * zoom - 2000
        let p = DeckPanel(dev: true)
        p.screenScale = screenScale
        p.fit(CGRect(x: left, y: -4000, width: c.width * zoom, height: c.height * zoom), store: store, nav: nav)
        p.orderFrontRegardless()
        RunLoop.main.run(until: Date() + 0.8)
        return p
    }

    /// 1x = 620×540 像素；2x = 1240×1080 像素（Thor 下屏默认模式：1x 屏、放大 2 倍）
    /// PD_SHOTS_LANG picks the language for this run only.
    public static func run(to dir: String) -> Int32 {
        let before = L10n.shared.language
        if let l = ProcessInfo.processInfo.environment["PD_SHOTS_LANG"] { L10n.shared.set(l) }
        defer { L10n.shared.set(before) }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        var bad = 0
        for (tag, zoom) in [("1x", 1.0), ("2x", 2.0)] {
            for name in Page.allCases.map(\.rawValue) + ["monitor", "monitor-notelemetry", "system-notelemetry", "settings", "noaccess", "waiting"] {
                let store = DeckStore.demo(conn: name == "waiting" ? .unpaired : .connected), nav = ThorRoot.Nav()
                if let p = Page(rawValue: name) { store.page = p }
                if name.hasPrefix("monitor") || name.hasPrefix("system") {
                    store.page = .system
                    store.monitorOpen = name.hasPrefix("monitor")
                    store.demoTelemetry(!name.hasSuffix("notelemetry"))
                }
                nav.settings = name == "settings" || name == "noaccess"
                store.demoSetAccess(name != "noaccess")
                let w = panel(zoom: zoom, screenScale: 1, store: store, nav: nav)
                let path = "\(dir)/\(name)-\(tag).png"
                if let i = image(of: w, nominal: true), let d = NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:]),
                   (try? d.write(to: URL(fileURLWithPath: path))) != nil {
                    print("\(path) \(i.width)x\(i.height)")
                } else { bad += 1; print("\(path) screenshot failed") }
                w.close()
            }
        }
        return bad == 0 ? 0 : 1
    }
}
