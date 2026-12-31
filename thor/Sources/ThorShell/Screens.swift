import AppKit
import CoreGraphics

/// 一块显示器，选屏只看这些
struct ScreenInfo: Equatable {
    var id: UInt32
    var uuid: String
    var name: String
    /// AppKit 坐标（左下原点）
    var frame: CGRect
    var scale: CGFloat
    /// 面板的原生像素。系统没标原生模式时为 nil
    var native: CGSize?
    /// 有没有正好 1240×1080 像素的模式
    var has1240x1080: Bool
    var main: Bool
}

enum ScreenPick {
    static let bottom = CGSize(width: 1240, height: 1080)

    /// 壳该盖哪块屏；nil = 不开窗口，等屏幕变化。主屏永远不选，哪怕 PD_SCREEN 指的就是它
    /// （下屏拔掉后，剩下的那块会变成主屏）。
    /// want：PD_SCREEN，显示器 UUID、CGDirectDisplayID 或名字
    static func pick(_ all: [ScreenInfo], want: String?) -> ScreenInfo? {
        let others = all.filter { !$0.main }
        if let w = want, !w.isEmpty {
            return others.first { (!$0.uuid.isEmpty && $0.uuid.lowercased() == w.lowercased()) || String($0.id) == w || $0.name == w }
        }
        return others.first { $0.native.map { $0 == bottom } ?? $0.has1240x1080 }
    }

    @MainActor static func current() -> [ScreenInfo] {
        NSScreen.screens.compactMap { s in
            guard let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value else { return nil }
            let opts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue!] as CFDictionary
            let modes = CGDisplayCopyAllDisplayModes(id, opts) as? [CGDisplayMode] ?? []
            let px = { (m: CGDisplayMode) in CGSize(width: m.pixelWidth, height: m.pixelHeight) }
            let nativeFlag: UInt32 = 0x0200_0000     // IOGraphicsTypes.h kDisplayModeNativeFlag
            let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue()
            return ScreenInfo(id: id, uuid: u.map { CFUUIDCreateString(nil, $0) as String } ?? "", name: s.localizedName,
                              frame: s.frame, scale: s.backingScaleFactor,
                              native: modes.first { $0.ioFlags & nativeFlag != 0 }.map(px),
                              has1240x1080: modes.contains { px($0) == bottom }, main: CGDisplayIsMain(id) != 0)
        }
    }
}
