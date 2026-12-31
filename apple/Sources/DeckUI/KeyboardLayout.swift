import Foundation

/// 键盘几何。生产渲染和 DeckLayoutTests 用同一份，测试测的就是屏幕上的键。
/// MacBook 布局照搬 duo-app `KeyboardDeck.swift:32-76`：每行 15 个单位、单一间距 g、半高 F 行、倒 T 方向键、
/// 触控板宽 = 两个 command 外沿，高度不超过 1.6:1；竖长条（剩余高度富余）时触控板撑满托盘宽放在键盘上面。
struct KeyboardLayout {
    struct Cap {
        let name: String
        let frame: CGRect
        /// 修饰键文字贴右下（键盘右半边的 delete / return / shift / command / option，同 MacBook 键帽）
        var trailing = false
    }
    let rows: [[Cap]]
    let tray: CGSize
    /// 触控板井（托盘坐标）；放不下为 nil
    let pad: CGRect?
    /// MacBook 布局的 F 行整条；有 Touch Bar 画面时由画面顶替（同 MacBook Pro）
    let touchBar: CGRect?
    let mac: Bool
    let inputHeight: CGFloat
    let inputGap: CGFloat

    /// input = false：没有整段输入框（Thor 下屏），高度全给键盘和触控板
    init(_ layout: DeckLayout, symbols: Bool, trackpad: Bool = true, input: Bool = true, globe: Bool = false) {
        mac = layout.fullKeys
        inputHeight = !input ? 0 : layout.short ? 36 : 50
        inputGap = !input ? 0 : layout.short ? 6 : 10
        let w = layout.page.width
        let h = max(0, layout.page.height - inputHeight - inputGap)
        let r = mac ? Self.macBook(w, h, trackpad, globe) : Self.phone(w, h, symbols, trackpad, globe)
        rows = r.rows; tray = r.tray; pad = r.pad; touchBar = r.touchBar
    }

    private typealias Result = (rows: [[Cap]], tray: CGSize, pad: CGRect?, touchBar: CGRect?)

    private static func macBook(_ W: CGFloat, _ H: CGFloat, _ trackpad: Bool, _ globe: Bool) -> Result {
        let g: CGFloat = 5, side: CGFloat = 9
        let unit = max(0, (W - side * 2 - g * 14) / 15)
        let fnShare: CGFloat = 0.55
        let roomForKeys = H - g * 4 - g * 5
        let keyH = max(0, min(unit * 0.9, 44, roomForKeys / (5 + fnShare))).rounded(.down)
        let fnH = (keyH * fnShare).rounded()
        let keysH = fnH + keyH * 5 + g * 5
        let padRoom = H - g * 2 - keysH - g * 4 - g * 2
        let macPadW = unit * 7.5 + g * 6.5
        let tall = padRoom > macPadW / 1.6 * 1.4
        let padW = tall ? W - side * 2 : macPadW
        let padH = tall ? padRoom : min(padRoom, padW / 1.6)
        let showPad = trackpad && padH > 60

        var y = g * 2
        var pad: CGRect? = nil
        if showPad && tall {
            pad = CGRect(x: side, y: y, width: padW, height: padH)
            y += padH + g * 2
        }
        var rows: [[Cap]] = []
        let fnY = y
        for (i, row) in LayoutKeys.mac(globe).enumerated() {
            let rh = i == 0 ? fnH : keyH
            var x = side
            var caps: [Cap] = []
            for key in row {
                let kw = unit * key.width + g * (key.width - 1)
                if key.name == "arrows" {
                    // Duo ArrowCluster：← → 半高贴底，↑↓ 上下各半高，中间 2pt
                    let w3 = (kw - g * 2) / 3, half = (rh - 2) / 2
                    caps.append(Cap(name: "left", frame: CGRect(x: x, y: y + rh - half, width: w3, height: half)))
                    caps.append(Cap(name: "up", frame: CGRect(x: x + w3 + g, y: y, width: w3, height: half)))
                    caps.append(Cap(name: "down", frame: CGRect(x: x + w3 + g, y: y + rh - half, width: w3, height: half)))
                    caps.append(Cap(name: "right", frame: CGRect(x: x + 2 * (w3 + g), y: y + rh - half, width: w3, height: half)))
                } else {
                    let f = CGRect(x: x, y: y, width: kw, height: rh)
                    caps.append(Cap(name: key.name, frame: f, trailing: f.midX > W / 2))
                }
                x += kw + g
            }
            rows.append(caps)
            y += rh + g
        }
        y -= g
        if showPad && !tall {
            y += g * 4
            pad = CGRect(x: side + (W - side * 2 - padW) / 2, y: y, width: padW, height: padH)
            y += padH
        }
        let bar = CGRect(x: side, y: fnY, width: W - side * 2, height: fnH)
        return (rows, CGSize(width: W, height: y + g * 2), pad, bar)
    }

    /// 窄屏（外屏、矮屏）：手机式字母区。键高封顶 46（Duo 键帽 min(unit*0.9, 44)），方向键两行各 ≥ 34；
    /// 剩下的高度照 Duo「竖长条」做法给触控板，撑满托盘宽、放在键盘上面（KeyboardDeck.swift:45-53）。
    private static func phone(_ width: CGFloat, _ H: CGFloat, _ symbols: Bool, _ trackpad: Bool, _ globe: Bool) -> Result {
        let keys = LayoutKeys.phone(symbols, globe)
        let gap: CGFloat = 5, padding: CGFloat = 8
        let room = H - 2 * padding - gap * CGFloat(keys.count - 1)
        let arrowMin: CGFloat = 34
        let bottom = 2 * arrowMin + gap
        let normal = min(46, max(28, (room - bottom) / 5))
        let heights = [normal, normal, normal, normal, normal, bottom]
        let keysH = heights.reduce(0, +) + gap * CGFloat(keys.count - 1)
        let spare = H - 2 * padding - keysH - gap * 2
        var y = padding
        var pad: CGRect? = nil
        if trackpad && spare >= 120 {
            pad = CGRect(x: padding, y: y, width: width - 2 * padding, height: spare)
            y += spare + gap * 2
        }
        var result: [[Cap]] = []
        for (i, row) in keys.enumerated() {
            let h = heights[i]
            let unit = max(0, width - 2 * padding + gap) / row.reduce(0) { $0 + $1.width }
            var x = padding
            var caps: [Cap] = []
            for key in row {
                let span = unit * key.width
                if key.name == "arrows" {
                    let step = span / 3
                    let half = (h + gap) / 2
                    for (name, col, line) in [("left", 0, 1), ("up", 1, 0), ("down", 1, 1), ("right", 2, 1)] {
                        let frame = CGRect(x: x + CGFloat(col) * step, y: y + CGFloat(line) * half,
                                           width: max(0, step - gap), height: half - gap)
                        caps.append(Cap(name: name, frame: frame))
                    }
                } else if !key.name.isEmpty {
                    caps.append(Cap(name: key.name, frame: CGRect(x: x, y: y, width: max(0, span - gap), height: h)))
                }
                x += span
            }
            result.append(caps)
            y += h + gap
        }
        return (result, CGSize(width: width, height: y - gap + padding), pad, nil)
    }
}

private struct Key {
    let name: String
    let width: CGFloat
    init(_ name: String, _ width: CGFloat = 1) { self.name = name; self.width = width }
}
private enum LayoutKeys {
    static func chars(_ s: String) -> [Key] { s.map { Key(String($0)) } }
    /// Duo KeyboardDeck.swift:19-30。caps lock 的位置放 control（protocol/keycodes.json 没有 caps lock）
    static func mac(_ globe: Bool) -> [[Key]] { [
        [Key("esc", 1.5)] + (1...12).map { Key("f\($0)", 13.5 / 12) },
        chars("`1234567890-=") + [Key("delete", 2)],
        [Key("tab", 1.5)] + chars("qwertyuiop[]") + [Key("\\", 1.5)],
        [Key("ctrl", 1.75)] + chars("asdfghjkl;'") + [Key("enter", 2.25)],
        [Key("shift", 2.25)] + chars("zxcvbnm,./") + [Key("shift", 2.75)],
        [Key("fn"), Key("ctrl"), Key("opt"), Key("cmd", 1.25)] + (globe ? [Key("globe", 1.25), Key("space", 3.75)] : [Key("space", 5)])
            + [Key("cmd", 1.25), Key("opt"), Key("arrows", 3.5)]
    ] }
    static func phone(_ symbols: Bool, _ globe: Bool) -> [[Key]] {
        [
            ["esc", "tab", "ctrl", "opt", "cmd", "fn"].map { Key($0) },
            chars("1234567890"),
            symbols ? chars("`-=[]\\;',.") : chars("qwertyuiop"),
            symbols ? ["home", "pageup", "pagedown", "end", "forward_delete"].map { Key($0) }
                    : [Key("", 0.5)] + chars("asdfghjkl") + [Key("", 0.5)],
            [Key("shift", 1.5)] + chars(symbols ? ",./;'-=" : "zxcvbnm") + [Key("delete", 1.5)],
            globe ? [Key("toggle", 1.25), Key("globe", 1.25), Key("space", 2.25), Key("arrows", 3.6), Key("enter", 1.65)]
                  : [Key("toggle", 1.35), Key("space", 3.2), Key("arrows", 3.6), Key("enter", 1.85)]
        ]
    }
}
