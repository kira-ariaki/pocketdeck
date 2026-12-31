// 协议 v1 的线上类型（docs/protocol.md）。DeckUI 只通过这些类型和 DeckStore 打交道。
import Foundation

public enum Mod: String, Codable, CaseIterable, Sendable { case cmd, shift, opt, ctrl, fn }

public enum Action: Equatable, Sendable {
    case shortcut(keys: [String])
    case launch(bundleID: String)
    case activate(bundleID: String?, pid: Int?)
    case system(op: String)
    case ref(id: String)
}

/// 面板条目（§8.1）。`icon` 是 Lucide 图标名，DeckUI 自己映射成 SF Symbol。
public struct Item: Identifiable, Equatable, Sendable {
    public var id: String
    public var label: String
    public var icon: String?
    public var action: Action
    public init(id: String, label: String, icon: String?, action: Action) {
        self.id = id; self.label = label; self.icon = icon; self.action = action
    }
}

public struct Deck: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var cols: Int
    public var rows: Int
    public var items: [Item]
    public init(id: String, title: String, cols: Int, rows: Int, items: [Item]) {
        self.id = id; self.title = title; self.cols = cols; self.rows = rows; self.items = items
    }
}

/// 应用条目。`iconPNG` 是 Host 发来的 96×96 PNG（data URL 已解码），同一 bundle 只解一次。
public struct AppEntry: Identifiable, Equatable, Sendable {
    public var id: String { bundleID }
    public var bundleID: String
    public var name: String
    public var iconPNG: Data?
    public var running: Bool
    public var active: Bool
    public var pid: Int?
    public init(bundleID: String, name: String, iconPNG: Data?, running: Bool, active: Bool, pid: Int?) {
        self.bundleID = bundleID; self.name = name; self.iconPNG = iconPNG
        self.running = running; self.active = active; self.pid = pid
    }
}

public struct Apps: Equatable, Sendable {
    public var favorites: [AppEntry]
    public var running: [AppEntry]
    public init(favorites: [AppEntry] = [], running: [AppEntry] = []) {
        self.favorites = favorites; self.running = running
    }
}

/// 前台应用。DeckUI 以 `bundleID` 变化作为「面板换应用」动画的触发点。
public struct AppContext: Equatable, Sendable {
    public var bundleID: String
    public var name: String
    public init(bundleID: String, name: String) { self.bundleID = bundleID; self.name = name }
}

public struct HostInfo: Equatable, Sendable {
    public var name: String
    public var os: String
    public var version: String
    public init(name: String, os: String, version: String) { self.name = name; self.os = os; self.version = version }
}

public struct Lease: Equatable, Sendable {
    public var held: Bool
    public var byOther: Bool
    public init(held: Bool = false, byOther: Bool = false) { self.held = held; self.byOther = byOther }
}

/// §10 sys。读不到的是 nil，UI 显示 N/A，不填估计值。
public struct SysReading: Equatable, Sendable {
    public var cpu: Double?
    public var memUsed: Double?
    public var memTotal: Double?
    public var batteryPct: Double?
    public var charging: Bool?
    public var temp: Double?
    public init(cpu: Double? = nil, memUsed: Double? = nil, memTotal: Double? = nil,
                batteryPct: Double? = nil, charging: Bool? = nil, temp: Double? = nil) {
        self.cpu = cpu; self.memUsed = memUsed; self.memTotal = memTotal
        self.batteryPct = batteryPct; self.charging = charging; self.temp = temp
    }
}

public enum ScrollPhase: String, Sendable { case b, c, e, mb, mc, me }
public enum GesturePhase: String, Sendable { case b, c, e }

/// §5.1 input.pointer（不含 seq/ts，由 Session 补）。
public enum PointerMsg: Equatable, Sendable {
    case move(dx: Double, dy: Double)
    case button(right: Bool, down: Bool, fresh: Bool)
    case scroll(dx: Double, dy: Double, phase: ScrollPhase?)
    case magnify(phase: GesturePhase, v: Double)
    case rotate(phase: GesturePhase, v: Double)
    case smartZoom
}
