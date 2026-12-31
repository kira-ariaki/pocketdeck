import Foundation

/// AYN 键的长短按判定（§15）。只有状态，没有系统调用，时间由外面给。
/// 长按在到时那一刻就生效，不等松手；短按在松手时生效。
public struct AynPress {
    public enum Act: Equatable { case none, arm(Int), short, long }
    public static let longSec = 0.45
    /// 内核最多让这个键按住 2 秒就自己松开。比这更久还没等到抬起，就当抬起丢了
    public static let lostSec = 2.5

    private var held = false, fired = false
    private var gen = 0
    private var downAt = 0.0
    public init() {}

    /// 返回 .arm(g)：过 longSec 秒后调 timeout(g)
    public mutating func down(at t: Double) -> Act {
        if held, t - downAt < Self.lostSec { return .none }
        held = true; fired = false; downAt = t; gen += 1
        return .arm(gen)
    }

    public mutating func timeout(_ g: Int) -> Act {
        guard held, !fired, g == gen else { return .none }
        fired = true
        return .long
    }

    public mutating func up(at t: Double) -> Act {
        guard held else { return .none }
        held = false
        if fired { return .none }
        return t - downAt >= Self.longSec ? .long : .short      // 定时器来晚了，按实际时长算
    }
}
