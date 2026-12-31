// 键盘：keycodes.json（Bundle.module）键名→键码；修饰键三态与按住自动重复照 早先网页版的 keys.ts。
// 修饰键：点一下 once（只管下一个键），350ms 内再点 lock，再点 off；once 在下一个非修饰键抬起后清掉。
// 自动重复：按下 400ms 后每 60ms 发一次 rep=true。
import Foundation

struct KeyTable: Sendable {
    let keys: [String: Int]
    let modifiers: [String: Int]
    let shifted: [String: String]

    static let shared: KeyTable = {
        guard let u = Bundle.module.url(forResource: "keycodes", withExtension: "json"),
              let d = try? Data(contentsOf: u),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else {
            return KeyTable(keys: [:], modifiers: [:], shifted: [:])
        }
        return KeyTable(keys: o["keys"] as? [String: Int] ?? [:],
                        modifiers: o["modifiers"] as? [String: Int] ?? [:],
                        shifted: o["shifted"] as? [String: String] ?? [:])
    }()

    /// 键名 → (键码, 需要额外加的修饰)。修饰键名本身返回它的键码。
    func resolve(_ name: String) -> (code: Int, extra: [Mod])? {
        if let c = keys[name] { return (c, []) }
        if let b = shifted[name], let c = keys[b] { return (c, [.shift]) }
        if let c = modifiers[name] { return (c, []) }
        return nil
    }
}

/// 定时器抽象：真实现走主队列，测试用假的手动推进
@MainActor
protocol Scheduler: AnyObject {
    func after(_ seconds: Double, _ f: @escaping @MainActor () -> Void) -> Cancellable
}

@MainActor
final class Cancellable {
    private var cancelled = false
    private let onCancel: () -> Void
    init(_ onCancel: @escaping () -> Void = {}) { self.onCancel = onCancel }
    var isCancelled: Bool { cancelled }
    func cancel() { if !cancelled { cancelled = true; onCancel() } }
}

@MainActor
final class MainQueueScheduler: Scheduler {
    func after(_ seconds: Double, _ f: @escaping @MainActor () -> Void) -> Cancellable {
        let c = Cancellable()
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, seconds)) {
            MainActor.assumeIsolated { if !c.isCancelled { f() } }
        }
        return c
    }
}

@MainActor
final class KeyEngine {
    static let modOrder: [Mod] = [.cmd, .shift, .opt, .ctrl, .fn]
    static let repeatDelay = 0.4
    static let repeatEvery = 0.06
    static let doubleTap = 0.35
    static let textChunk = 2000

    let table: KeyTable
    let scheduler: Scheduler
    let now: () -> Double                         // 秒
    /// (code, down, mods, rep)
    var sendKey: (Int, Bool, [String], Bool) -> Void = { _, _, _, _ in }
    var sendText: (String) -> Void = { _ in }
    var onModsChange: ([Mod: ModState]) -> Void = { _ in }

    private(set) var mods: [Mod: ModState] = [:]
    private var lastModTap: [Mod: Double] = [:]
    private struct Held { let code: Int; let mods: [String]; let isMod: Bool; var timer: Cancellable? }
    private var held: [String: Held] = [:]

    init(table: KeyTable = .shared, scheduler: Scheduler, now: @escaping () -> Double) {
        self.table = table; self.scheduler = scheduler; self.now = now
        for m in Self.modOrder { mods[m] = .off }
    }

    var activeMods: [Mod] { Self.modOrder.filter { (mods[$0] ?? .off) != .off } }

    // MARK: 上滑出符号
    /// 按下还没定是哪个字的键
    private var flicking: (name: String, symbol: String, timer: Cancellable)?
    /// 按这么久没滑，就当普通按下（之后照常自动重复）
    static let flickWait = 0.25

    func flickDown(_ name: String, symbol: String) {
        commitFlick()
        // 有修饰键就是快捷键，立即发
        guard activeMods.isEmpty else { keyDown(name); return }
        flicking = (name, symbol, scheduler.after(Self.flickWait) { [weak self] in self?.commitFlick() })
    }
    func flick(_ name: String) -> Bool {
        guard let f = flicking, f.name == name else { return false }
        f.timer.cancel(); flicking = nil
        keyDown(f.symbol); keyUp(f.symbol)
        return true
    }
    /// 等着的键定为普通按下。别的键按下前也先走这里，字的顺序不会乱
    private func commitFlick() {
        guard let f = flicking else { return }
        f.timer.cancel(); flicking = nil
        keyDown(f.name)
    }

    func tapMod(_ m: Mod) {
        commitFlick()
        let t = now()
        let s = mods[m] ?? .off
        let quick = t - (lastModTap[m] ?? -1e9) < Self.doubleTap
        lastModTap[m] = t
        mods[m] = s == .off ? .once : (s == .once && quick ? .lock : .off)
        onModsChange(mods)
    }

    func keyDown(_ name: String) {
        commitFlick()
        guard held[name] == nil, let r = table.resolve(name) else { return }
        let isMod = Mod(rawValue: name) != nil
        let ms = Self.modOrder.filter { activeMods.contains($0) || r.extra.contains($0) }.map(\.rawValue)
        var h = Held(code: r.code, mods: ms, isMod: isMod, timer: nil)
        sendKey(r.code, true, ms, false)
        if !isMod {
            h.timer = scheduler.after(Self.repeatDelay) { [weak self] in self?.repeatTick(name) }
        }
        held[name] = h
    }

    private func repeatTick(_ name: String) {
        guard var h = held[name] else { return }
        sendKey(h.code, true, h.mods, true)
        h.timer = scheduler.after(Self.repeatEvery) { [weak self] in self?.repeatTick(name) }
        held[name] = h
    }

    func keyUp(_ name: String) {
        if flicking?.name == name { commitFlick() }
        guard let h = held.removeValue(forKey: name) else { return }
        h.timer?.cancel()
        sendKey(h.code, false, h.mods, false)
        if !h.isMod { consumeOnce() }
    }

    func consumeOnce() {
        var ch = false
        for m in Self.modOrder where mods[m] == .once { mods[m] = .off; ch = true }
        if ch { onModsChange(mods) }
    }

    /// release_all（切页、进后台）：修饰键全部复位
    func resetMods() {
        guard mods.values.contains(where: { $0 != .off }) else { return }
        for m in Self.modOrder { mods[m] = .off }
        onModsChange(mods)
    }

    /// 断线、切页：丢掉按住状态，不补发抬起（Host 由 release_all/断开收尾）
    func dropAll() {
        flicking?.timer.cancel(); flicking = nil
        for h in held.values { h.timer?.cancel() }
        held.removeAll()
    }

    /// 整串文字；超过 2000 个 Unicode 标量分段（Host 按标量计数），不切开字形簇
    func typeText(_ s: String) {
        for c in Self.chunks(s, limit: Self.textChunk) { sendText(c) }
    }

    static func chunks(_ s: String, limit: Int) -> [String] {
        var out: [String] = []
        var cur = "", n = 0
        for ch in s {
            let k = ch.unicodeScalars.count
            if n + k > limit && !cur.isEmpty { out.append(cur); cur = ""; n = 0 }
            cur.append(ch); n += k
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }
}
