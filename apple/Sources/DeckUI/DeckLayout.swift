import Foundation

/// 页面骨架。size 是系统 TabView 给这一页的区域（已经让出侧边竖条或横条，安全区内），四周再留 6pt 浮起。
/// 页签、状态、设置都在系统竖条/横条里，这里不再扣页签条。
struct DeckLayout {
    let size: CGSize
    static let margin: CGFloat = 6

    var margin: CGFloat { Self.margin }
    var short: Bool { size.height < 500 }
    var page: CGSize { CGSize(width: max(0, size.width - 2 * margin), height: max(0, size.height - 2 * margin)) }
    /// MacBook 整键盘：页面宽 ≥ 640（键单位 ≥ 36.8pt、键高 ≥ 33，半高方向键 ≥ 15.5），外屏走手机式字母区。
    var fullKeys: Bool { page.width >= 640 && size.height >= 360 }
}
