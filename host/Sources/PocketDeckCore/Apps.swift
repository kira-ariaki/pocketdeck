import Foundation
import AppKit

/// 运行中应用与收藏应用（§8.1 apps），图标 96×96 PNG data URL，按 bundle 缓存。
public final class AppCatalog {
    var iconCache: [String: String] = [:]
    var nameCache: [String: String] = [:]

    public init() {}

    public func icon(bundleId: String, path: String?) -> String? {
        if let c = iconCache[bundleId] { return c }
        guard let p = path ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId)?.path else { return nil }
        let img = NSWorkspace.shared.icon(forFile: p)
        guard let url = AppCatalog.png96(img) else { return nil }
        iconCache[bundleId] = url
        return url
    }

    static func png96(_ img: NSImage) -> String? {
        let side = 96
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var rect = CGRect(x: 0, y: 0, width: side, height: side)
        guard let cg = img.cgImage(forProposedRect: &rect, context: nil, hints: [.ctm: AffineTransform(scale: 1)]) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let out = ctx.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: out)
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        return "data:image/png;base64," + png.base64EncodedString()
    }

    /// 收藏用的显示名：和运行中列表一样取系统当前语言的本地化名（Info.plist 里声明了混合本地化才拿得到中文）。
    public func displayName(bundleId: String, url: URL?) -> String {
        if let n = nameCache[bundleId] { return n }
        var n = bundleId
        if let url {
            n = (try? url.resourceValues(forKeys: [.localizedNameKey]))?.localizedName
                ?? FileManager.default.displayName(atPath: url.path)
            if n.hasSuffix(".app") { n = String(n.dropLast(4)) }
        }
        nameCache[bundleId] = n
        return n
    }

    /// 普通（有 Dock 图标）的运行中应用。同一 bundle 开了多个实例（例如另带 --user-data-dir 的 Chrome）时只列一个：
    /// 优先前台那个，否则取最早启动的。名字统一走 displayName，和收藏组一致。
    public func running() -> [(bundleId: String, name: String, pid: Int, active: Bool, path: String?)] {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var seen = [String: Int]()
        var out = [(bundleId: String, name: String, pid: Int, active: Bool, path: String?)]()
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && !$0.isTerminated }
        for a in apps {
            let b = a.bundleIdentifier!
            let active = a.processIdentifier == front
            let name = displayName(bundleId: b, url: a.bundleURL)
            let row = (bundleId: b, name: name, pid: Int(a.processIdentifier), active: active, path: a.bundleURL?.path)
            if let i = seen[b] {
                if active { out[i] = row }
                continue
            }
            seen[b] = out.count
            out.append(row)
        }
        return out
    }

    public func appsJSON(favorites: [String]) -> JSONObject {
        let run = running()
        var runJSON = [JSONObject]()
        for r in run {
            runJSON.append(["bundle_id": r.bundleId, "name": r.name, "icon": icon(bundleId: r.bundleId, path: r.path) ?? NSNull(),
                            "pid": r.pid, "active": r.active])
        }
        var favJSON = [JSONObject]()
        for b in favorites {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: b) else { continue }   // 本机没装的去掉
            let rs = run.filter { $0.bundleId == b }
            favJSON.append(["bundle_id": b, "name": displayName(bundleId: b, url: url),
                            "icon": icon(bundleId: b, path: url.path) ?? NSNull(),
                            "running": !rs.isEmpty, "active": rs.contains { $0.active }])
        }
        return ["favorites": favJSON, "running": runJSON]
    }

    public static func isInstalled(_ bundleId: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) != nil
    }

    public static func isRunning(bundleId: String?, pid: Int?) -> Bool {
        if let pid { return NSRunningApplication(processIdentifier: pid_t(pid)) != nil }
        if let b = bundleId { return !NSRunningApplication.runningApplications(withBundleIdentifier: b).isEmpty }
        return false
    }

    public static func frontmost() -> (String, String)? {
        guard let a = NSWorkspace.shared.frontmostApplication, let b = a.bundleIdentifier else { return nil }
        return (b, a.localizedName ?? b)
    }
}
