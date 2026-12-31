import Foundation
import CoreGraphics
import AppKit

/// §5 输入注入。事件记录由 Host 统一写（两种模式内容一致），注入器只负责「真正发给系统」这一半。
public protocol Injector: AnyObject {
    func move(dx: Double, dy: Double, drag: String?)
    func button(_ b: String, down: Bool, clicks: Int)
    func scroll(dx: Double, dy: Double, phase: String?)
    func gesture(_ g: String, phase: String?, v: Double?)
    func key(code: Int, down: Bool, mods: [String], rep: Bool)
    func text(_ s: String)
    /// 动作：launch / activate / system。返回错误码（nil 表示成功）。
    func launch(bundleId: String) -> String?
    func activate(bundleId: String?, pid: Int?) -> String?
    func system(_ op: String) -> String?
    func setVolume(_ level: Double)
    func nextInputSource()
}

/// 只记录、不发任何系统事件。
public final class RecordInjector: Injector {
    public init() {}
    public func move(dx: Double, dy: Double, drag: String?) {}
    public func button(_ b: String, down: Bool, clicks: Int) {}
    public func scroll(dx: Double, dy: Double, phase: String?) {}
    public func gesture(_ g: String, phase: String?, v: Double?) {}
    public func key(code: Int, down: Bool, mods: [String], rep: Bool) {}
    public func text(_ s: String) {}
    public func launch(bundleId: String) -> String? { nil }
    public func activate(bundleId: String?, pid: Int?) -> String? { nil }
    public func system(_ op: String) -> String? { nil }
    public func setVolume(_ level: Double) {}
    public func nextInputSource() {}
}

/// CGEvent 发到 .cghidEventTap。需要辅助功能授权，没有授权时系统静默丢弃。
public final class PostInjector: Injector {
    /// Unicode 串必须用 hidSystemState 源，nil 源会被丢掉。
    let textSource = CGEventSource(stateID: .hidSystemState)
    public init() {}

    static func flags(_ mods: [String]) -> CGEventFlags {
        var f = CGEventFlags()
        for m in mods {
            switch m {
            case "cmd": f.insert(.maskCommand)
            case "shift": f.insert(.maskShift)
            case "opt": f.insert(.maskAlternate)
            case "ctrl": f.insert(.maskControl)
            case "fn": f.insert(.maskSecondaryFn)
            default: break
            }
        }
        return f
    }

    // 取光标、取屏幕、发指针事件三处可替换：测试看事件落在哪，不真发
    var cursor: () -> CGPoint = { CGEvent(source: nil)?.location ?? .zero }
    var displays: () -> [DisplayInfo] = DisplayInfo.active
    var post: (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }

    /// 指针不许进的显示器（UUID 或 ID），nil = 不限制
    var exclude: String?
    private var fence = PointerFence()

    /// 当前全部屏幕，和其中不许进的那块。没设 exclude 时后者恒为 nil。
    private func layout() -> (screens: [CGRect], excluded: CGRect?) {
        let ds = displays()
        return (ds.map(\.bounds), exclude.flatMap { k in ds.first { $0.matches(k) }?.bounds })
    }

    /// 点击、滚动、手势发在哪：平时就是光标处；光标被触摸带进了不许进的屏，就是上屏最后的位置。
    private func anchor() -> CGPoint {
        let c = cursor()
        guard exclude != nil else { return c }
        let l = layout()
        guard let ex = l.excluded, l.screens.count > 1, ex.contains(c) else { return c }
        return fence.target(from: c, screens: l.screens, excluded: ex)
    }

    /// 滚动和手势按光标所在位置派发：光标在不许进的屏里时先挪回上屏
    private func leaveExcluded() {
        guard exclude != nil else { return }
        let c = cursor(), p = anchor()
        guard p != c else { return }
        if let e = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left) { post(e) }
    }

    /// 定时记一下光标位置：用真鼠标动过之后，「上屏最后位置」也是新的
    func observeCursor() {
        guard exclude != nil else { return }
        let l = layout()
        fence.observe(cursor(), screens: l.screens, excluded: l.excluded)
    }

    public func move(dx: Double, dy: Double, drag: String?) {
        let l = layout()
        let p = fence.target(from: cursor(), dx: dx, dy: dy, screens: l.screens, excluded: l.excluded)
        let type: CGEventType = drag == "left" ? .leftMouseDragged : drag == "right" ? .rightMouseDragged : .mouseMoved
        if let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: drag == "right" ? .right : .left) { post(e) }
    }

    public func button(_ b: String, down: Bool, clicks: Int) {
        let right = b == "right"
        let type: CGEventType = right ? (down ? .rightMouseDown : .rightMouseUp) : (down ? .leftMouseDown : .leftMouseUp)
        let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: anchor(), mouseButton: right ? .right : .left)
        e?.setIntegerValueField(.mouseEventClickState, value: Int64(max(clicks, 1)))
        if let e { post(e) }
    }

    /// 带 phase 的按连续触控板滚动发（CGScrollPhase began 1/changed 2/ended 4；Momentum begin 1/continuous 2/end 3）。
    public func scroll(dx: Double, dy: Double, phase: String?) {
        leaveExcluded()
        let idy = Int32(dy.rounded()), idx = Int32(dx.rounded())
        guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: idy, wheel2: idx, wheel3: 0) else { return }
        if let ph = phase {
            let p: Int64 = ["b": 1, "c": 2, "e": 4][ph] ?? 0
            let m: Int64 = ["mb": 1, "mc": 2, "me": 3][ph] ?? 0
            e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            e.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(idy))
            e.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: Int64(idx))
            e.setIntegerValueField(.scrollWheelEventScrollPhase, value: p)
            e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: m)
        }
        post(e)
    }

    /// 触控板手势：NSEventTypeGesture(29)，未公开字段号 55=类型 110=子类型 132=相位 113=缩放 114=旋转。
    public func gesture(_ g: String, phase: String?, v: Double?) {
        leaveExcluded()
        guard let e = CGEvent(source: nil), let t = CGEventType(rawValue: 29) else { return }
        e.type = t
        e.setIntegerValueField(CGEventField(rawValue: 55)!, value: 29)
        let hid: Int64 = ["b": 1, "c": 2, "e": 4][phase ?? "c"] ?? 2
        switch g {
        case "mag":
            e.setIntegerValueField(CGEventField(rawValue: 110)!, value: 8)
            e.setIntegerValueField(CGEventField(rawValue: 132)!, value: hid)
            e.setDoubleValueField(CGEventField(rawValue: 113)!, value: v ?? 0)
        case "rot":
            e.setIntegerValueField(CGEventField(rawValue: 110)!, value: 5)
            e.setIntegerValueField(CGEventField(rawValue: 132)!, value: hid)
            e.setDoubleValueField(CGEventField(rawValue: 114)!, value: v ?? 0)
        case "smart":
            e.setIntegerValueField(CGEventField(rawValue: 110)!, value: 22)
        default: return
        }
        post(e)
    }

    public func key(code: Int, down: Bool, mods: [String], rep: Bool) {
        let kc = CGKeyCode(truncatingIfNeeded: code)
        var f = PostInjector.flags(mods)
        if (123...126).contains(code) { f.insert(.maskNumericPad); f.insert(.maskSecondaryFn) }
        let e = CGEvent(keyboardEventSource: nil, virtualKey: kc, keyDown: down)
        e?.flags = f
        if rep { e?.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        e?.post(tap: .cghidEventTap)
    }

    func tap(_ code: CGKeyCode) {
        CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)?.post(tap: .cghidEventTap)
        CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)?.post(tap: .cghidEventTap)
    }

    public func text(_ s: String) {
        for ch in s {
            switch ch {
            case "\n", "\r\n", "\r": tap(36)
            case "\t": tap(48)
            default:
                let u = Array(String(ch).utf16)
                guard let d = CGEvent(keyboardEventSource: textSource, virtualKey: 0, keyDown: true),
                      let up = CGEvent(keyboardEventSource: textSource, virtualKey: 0, keyDown: false) else { continue }
                d.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u)
                up.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u)
                d.flags = []; up.flags = []
                d.post(tap: .cghidEventTap); up.post(tap: .cghidEventTap)
            }
        }
    }

    // MARK: 动作

    public func setVolume(_ level: Double) { OutputVolume.write(level) }

    public func nextInputSource() {
        DispatchQueue.main.async { if let id = KeyboardWatch.nextID() { KeyboardWatch.select(id) } }
    }

    public func launch(bundleId: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else { return "not_installed" }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, err in
            if let err { log("launch \(bundleId) failed: \(err.localizedDescription)") }
        }
        return nil
    }

    public func activate(bundleId: String?, pid: Int?) -> String? {
        var app: NSRunningApplication?
        if let pid { app = NSRunningApplication(processIdentifier: pid_t(pid)) }
        else if let bundleId { app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first }
        guard let app else { return "not_running" }
        app.activate()
        return nil
    }

    /// NX_KEYTYPE_*：SOUND_UP 0, SOUND_DOWN 1, BRIGHTNESS_UP 2, BRIGHTNESS_DOWN 3, MUTE 7, PLAY 16, NEXT 17, PREVIOUS 18。
    static let nxKeys: [String: Int] = ["volume_up": 0, "volume_down": 1, "brightness_up": 2, "brightness_down": 3,
                                        "mute": 7, "play_pause": 16, "next_track": 17, "prev_track": 18]

    func postNX(_ key: Int) {
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00)
            let data1 = (key << 16) | ((down ? 0xa : 0xb) << 8)
            let ev = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0,
                                        windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)
            ev?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    /// Mission Control 可执行文件：无参数 = 调度中心，"2" = App Exposé，"1" = 显示桌面。
    func runMissionControl(_ arg: String?) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/System/Applications/Mission Control.app/Contents/MacOS/Mission Control")
        p.arguments = arg.map { [$0] } ?? []
        do { try p.run() } catch { log("mission control launch failed: \(error)") }
    }

    public func system(_ op: String) -> String? {
        if let k = PostInjector.nxKeys[op] { postNX(k); return nil }
        switch op {
        case "mission_control": runMissionControl(nil)
        case "app_expose": runMissionControl("2")
        case "show_desktop": runMissionControl("1")
        case "launchpad":
            let cfg = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Apps.app"), configuration: cfg) { _, err in
                if let err { log("launchpad open failed: \(err.localizedDescription)") }
            }
        case "launchpad_toggle":
            // 只给 AYN 键用，客户端发不了（不在面板校验的名单里）。
            // Dock 自己的开关通知，不经过按键注入；没有这个私有函数时退回打开 Apps.app，不激活它
            typealias Send = @convention(c) (CFString, Int32) -> Int32
            if let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CoreDockSendNotification") {     // RTLD_DEFAULT
                _ = unsafeBitCast(p, to: Send.self)("com.apple.launchpad.toggle" as CFString, 0)
                return nil
            }
            log("launchpad: CoreDockSendNotification not found, opening Apps.app")
            let quiet = NSWorkspace.OpenConfiguration()
            quiet.activates = false
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Apps.app"), configuration: quiet) { _, err in
                if let err { log("launchpad open failed: \(err.localizedDescription)") }
            }
        case "lock_screen":
            // ctrl+cmd+q
            let f: CGEventFlags = [.maskControl, .maskCommand]
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: 12, keyDown: down)
                e?.flags = f
                e?.post(tap: .cghidEventTap)
            }
        default: return "bad_action"
        }
        return nil
    }
}
