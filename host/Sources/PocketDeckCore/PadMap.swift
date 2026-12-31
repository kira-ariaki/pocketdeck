import Foundation

/// Thor 手柄的一次读数：内核 `kern.thor_pad`（thor-pad=4）的 32 字节，ThorPad.h `thor_pad_live`。
/// 摇杆满程 1408，上和左为负；扳机 0…1552。
struct PadState: Equatable {
    var buttons: UInt16 = 0
    var lt = 0, rt = 0, lx = 0, ly = 0, rx = 0, ry = 0
    var frames: UInt32 = 0, ageMs: UInt32 = 0, ctl: UInt32 = 0

    init() {}
    init?(bytes b: [UInt8]) {
        guard b.count == 32 else { return nil }
        func u32(_ i: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(b[i + $1]) << (8 * UInt32($1)) } }
        func i16(_ i: Int) -> Int { Int(Int16(bitPattern: UInt16(b[i]) | UInt16(b[i + 1]) << 8)) }
        guard u32(0) == 0x3150_4154 else { return nil }
        frames = u32(4); ageMs = u32(8); ctl = u32(12)
        buttons = UInt16(b[16]) | UInt16(b[17]) << 8
        lt = i16(18); rt = i16(20); lx = i16(22); ly = i16(24); rx = i16(26); ry = i16(28)
    }
}

/// 键的位。A/B/X/Y 按机身印的字：A 在右，B 在下，X 在上，Y 在左。桌面模式只认印的字，跟游戏里的键位设置无关。
enum PadKey {
    static let up: UInt16 = 1 << 0, down: UInt16 = 1 << 1, left: UInt16 = 1 << 2, right: UInt16 = 1 << 3
    static let x: UInt16 = 1 << 4, y: UInt16 = 1 << 5, a: UInt16 = 1 << 6, b: UInt16 = 1 << 7
    static let l1: UInt16 = 1 << 8, r1: UInt16 = 1 << 9, select: UInt16 = 1 << 10, start: UInt16 = 1 << 11
    static let back: UInt16 = 1 << 15
}

enum PadOut: Equatable {
    case move(Double, Double), scroll(Double, Double)
    case button(String, Bool)
    case key(Int, down: Bool, rep: Bool)
    case back, keyboard, missionControl, launchpad
    /// 换模式：游戏 ↔ 桌面
    case toggle
}

/// 手柄 → 指针和按键。纯逻辑，时间由外面给（秒）。
struct PadMap {
    private(set) var desktop = false
    /// 换模式或断流以后，全部松开才重新认键
    private var wait = false
    private var prev: UInt16 = 0, last: Double?
    private var heldButtons = Set<String>(), heldKeys: [Int: Double] = [:]      // 键 → 下次连发的时间
    private var carry = (x: 0.0, y: 0.0, sx: 0.0, sy: 0.0)
    private var chordAt: Double?, chordFired = false, bothSeen = false

    static let holdSec = 0.6, repeatDelay = 0.4, repeatEvery = 0.07
    static let deadzone = 0.14, pointerSpeed = 1500.0, scrollSpeed = 1400.0
    private static let arrows: [(UInt16, Int)] = [(PadKey.up, 126), (PadKey.down, 125), (PadKey.left, 123), (PadKey.right, 124)]

    mutating func set(desktop on: Bool) -> [PadOut] {
        guard on != desktop else { return [] }
        desktop = on
        return release()
    }
    /// 松开按着的一切
    mutating func release() -> [PadOut] {
        let out = heldButtons.sorted().map { PadOut.button($0, false) } + heldKeys.keys.sorted().map { PadOut.key($0, down: false, rep: false) }
        heldButtons = []; heldKeys = [:]; carry = (0, 0, 0, 0); prev = 0; wait = true
        return out
    }

    /// 圆形死区，之后按平方加速：轻推走得慢
    static func curve(_ x: Int, _ y: Int) -> (Double, Double) {
        let fx = Double(x) / 1408, fy = Double(y) / 1408, m = (fx * fx + fy * fy).squareRoot()
        guard m > deadzone else { return (0, 0) }
        let v = min((m - deadzone) / (1 - deadzone), 1)
        return (fx / m * v * v, fy / m * v * v)
    }

    mutating func step(_ s: PadState, at t: Double) -> [PadOut] {
        let dt = min(max(t - (last ?? t), 0), 0.05)
        last = t
        let b = s.buttons, both = PadKey.select | PadKey.start
        if b & PadKey.back != 0 || b & both == both {
            if chordAt == nil { chordAt = t }
            if !chordFired, t - chordAt! >= Self.holdSec { chordFired = true; return [.toggle] }
        } else { chordAt = nil; chordFired = false }
        guard desktop else { return [] }
        if wait {
            guard b == 0 else { return [] }
            wait = false; bothSeen = false
        }
        var out = [PadOut]()
        let press = b & ~prev, lift = prev & ~b
        for (bit, name) in [(PadKey.a, "left"), (PadKey.x, "right")] {
            if press & bit != 0 { heldButtons.insert(name); out.append(.button(name, true)) }
            if lift & bit != 0 { heldButtons.remove(name); out.append(.button(name, false)) }
        }
        if press & PadKey.b != 0 { out.append(.back) }
        if press & PadKey.y != 0 { out.append(.keyboard) }
        if press & PadKey.l1 != 0 { out += Self.tap(53) }       // esc
        if press & PadKey.r1 != 0 { out += Self.tap(36) }       // return
        // SELECT、START、BACK 松开才算，按住是换模式
        if b & both == both { bothSeen = true }
        if !bothSeen {
            if lift & PadKey.start != 0 { out.append(.missionControl) }
            if lift & PadKey.select != 0 { out.append(.launchpad) }
        }
        if b & both == 0 { bothSeen = false }
        if lift & PadKey.back != 0 { out += Self.tap(53) }
        for (bit, code) in Self.arrows {
            if press & bit != 0 { heldKeys[code] = t + Self.repeatDelay; out.append(.key(code, down: true, rep: false)) }
            else if lift & bit != 0 { heldKeys[code] = nil; out.append(.key(code, down: false, rep: false)) }
            else if let next = heldKeys[code], t >= next { heldKeys[code] = t + Self.repeatEvery; out.append(.key(code, down: true, rep: true)) }
        }
        prev = b
        // L2 按下变慢（对准小按钮），R2 按下变快
        let gain = s.lt > 500 ? 0.3 : s.rt > 500 ? 1.8 : 1
        let p = Self.curve(s.lx, s.ly), w = Self.curve(s.rx, s.ry)
        carry.x += p.0 * Self.pointerSpeed * gain * dt; carry.y += p.1 * Self.pointerSpeed * gain * dt
        carry.sx -= w.0 * Self.scrollSpeed * dt; carry.sy -= w.1 * Self.scrollSpeed * dt      // 推上 = 往上翻
        let mx = carry.x.rounded(.towardZero), my = carry.y.rounded(.towardZero)
        let sx = carry.sx.rounded(.towardZero), sy = carry.sy.rounded(.towardZero)
        if mx != 0 || my != 0 { carry.x -= mx; carry.y -= my; out.append(.move(mx, my)) }
        if sx != 0 || sy != 0 { carry.sx -= sx; carry.sy -= sy; out.append(.scroll(sx, sy)) }
        return out
    }
    private static func tap(_ c: Int) -> [PadOut] { [.key(c, down: true, rep: false), .key(c, down: false, rep: false)] }

    /// B 的「返回」：有前进后退的应用发 cmd+[，别处发 esc
    static let historyApps: Set<String> = ["com.apple.Safari", "com.apple.finder", "com.apple.systempreferences", "com.apple.AppStore",
                                           "com.google.Chrome", "com.microsoft.edgemac", "org.mozilla.firefox"]
    static func backKey(_ bundle: String) -> (code: Int, mods: [String]) { historyApps.contains(bundle) ? (33, ["cmd"]) : (53, []) }
}
