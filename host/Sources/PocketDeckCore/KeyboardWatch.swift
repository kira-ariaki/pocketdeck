// SPDX-License-Identifier: BSD-2-Clause-Patent
// Copyright (c) 2026, OPPO Pad Mini (OPD2515) Native macOS Port contributors. Copyright (c) 2026, UniXNU contributors.
// Derived from OPDFocusMonitor.swift and OPDInputSourceManager.swift (OPPO-Pad-Mini-macOS-Release ee6cb56, via ThorControl d2b7c6b).
// See NOTICE and LICENSES/. Changed for PocketDeck, 2026-12: reduced to "is a text field focused" and "which input source is on",
// reported as the `kbd` message; no windows, no double tap, no OPD input method, no accessibility writes to other apps.
//
// 键盘状态（protocol.md §14）：当前输入法，和前台应用的焦点是不是在文字框里。没人订阅就不观察。
import AppKit
import ApplicationServices
import Carbon
import Foundation

struct InputSource: Equatable {
    var id: String, name: String, short: String

    static func short(id: String, name: String) -> String {
        let l = id.lowercased()
        if l.contains("shuangpin") { return ht("Shuangpin") }
        if l.contains("itabc") || l.contains("pinyin") || l.contains("rime") { return ht("Pinyin") }
        if l.contains("wubi") { return ht("Wubi") }
        if l.hasSuffix(".abc") { return "ABC" }
        if l.hasSuffix(".us") { return ht("English") }
        return String(name.prefix(4))
    }
    /// 下一个；当前的不在表里就从头来；只有一个时没有下一个
    static func next(after current: String?, in ids: [String]) -> String? {
        guard ids.count > 1 else { return nil }
        guard let i = ids.firstIndex(where: { $0 == current }) else { return ids[0] }
        return ids[(i + 1) % ids.count]
    }
}

/// TIS 只能在主线程用；AX 查询放自己的队列，前台应用卡住时不拖住别的。除 `inspect` 外都在主线程调。
final class KeyboardWatch {
    var onInput: (InputSource?, Int) -> Void = { _, _ in }
    /// nil = 不知道（没有辅助功能授权）
    var onEditing: (Bool?) -> Void = { _ in }
    private var inputOn = false, focusOn = false
    private var tokens: [NSObjectProtocol] = [], appToken: NSObjectProtocol?
    private var observer: AXObserver?, pid: pid_t = 0
    private var generation = 0
    private var leave: DispatchWorkItem?
    private let axQueue = DispatchQueue(label: "me.ariaki.pocketdeck.axfocus", qos: .userInitiated)
    /// 焦点在两个框之间跳时会短暂落空，等这么久再报离开
    static let leaveDelay = 0.16

    func set(input: Bool, focus: Bool) {
        if input != inputOn {
            inputOn = input
            let c = DistributedNotificationCenter.default()
            if input {
                for n in [kTISNotifySelectedKeyboardInputSourceChanged, kTISNotifyEnabledKeyboardInputSourcesChanged] {
                    tokens.append(c.addObserver(forName: Notification.Name(n! as String), object: nil, queue: .main) { [weak self] _ in self?.readInput() })
                }
                readInput()
            } else { tokens.forEach(c.removeObserver); tokens = [] }
        }
        if focus != focusOn {
            focusOn = focus
            let c = NSWorkspace.shared.notificationCenter
            if focus {
                appToken = c.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.follow() }
                follow()
            } else {
                appToken.map(c.removeObserver); appToken = nil
                detach(); leave?.cancel(); generation += 1
            }
        }
    }

    // MARK: 输入法

    private static func string(_ s: TISInputSource, _ k: CFString) -> String? {
        TISGetInputSourceProperty(s, k).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String }
    }
    private static func current() -> TISInputSource? { TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() }
    private static func ids() -> [String] {
        let filter = [kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as Any,
                      kTISPropertyInputSourceIsEnabled as String: true, kTISPropertyInputSourceIsSelectCapable as String: true] as CFDictionary
        let l = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] ?? []
        return l.compactMap { string($0, kTISPropertyInputSourceID) }
    }
    func readInput() {
        let c = Self.current().flatMap { s in
            Self.string(s, kTISPropertyInputSourceID).map { id -> InputSource in
                let name = Self.string(s, kTISPropertyLocalizedName) ?? id
                return InputSource(id: id, name: name, short: InputSource.short(id: id, name: name))
            }
        }
        onInput(c, Self.ids().count)
    }
    static func nextID() -> String? { InputSource.next(after: current().flatMap { string($0, kTISPropertyInputSourceID) }, in: ids()) }
    static func select(_ id: String) {
        let l = TISCreateInputSourceList([kTISPropertyInputSourceID as String: id] as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource]
        guard let s = l?.first else { return }
        let rc = TISSelectInputSource(s)
        if rc != noErr { log("input source \(id): select failed \(rc)") }
    }

    // MARK: 焦点

    /// 换到当前的前台应用上观察。授权变化时也调一次。
    func follow() {
        guard focusOn else { return }
        guard AXIsProcessTrusted() else { detach(); onEditing(nil); return }
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else { return }
        if app.processIdentifier != pid || observer == nil { attach(app.processIdentifier) }
        evaluate()
    }
    private func attach(_ p: pid_t) {
        detach()
        pid = p
        var o: AXObserver?
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard AXObserverCreate(p, { _, _, _, ref in
            ref.map { Unmanaged<KeyboardWatch>.fromOpaque($0).takeUnretainedValue().evaluate() }
        }, &o) == .success, let o else { return }
        let app = AXUIElementCreateApplication(p)
        AXUIElementSetMessagingTimeout(app, 0.08)
        for n in [kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification] { AXObserverAddNotification(o, app, n as CFString, me) }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes)
        observer = o
    }
    private func detach() {
        if let o = observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes) }
        observer = nil; pid = 0
    }
    private func evaluate() {
        generation += 1
        let gen = generation, p = pid
        guard p != 0 else { return }
        axQueue.async { [weak self] in
            let on = Self.focusedIsText(p)
            DispatchQueue.main.async {
                guard let self, self.focusOn, self.generation == gen else { return }
                self.leave?.cancel()
                if on { self.onEditing(true); return }
                let w = DispatchWorkItem { [weak self] in
                    guard let self, self.focusOn, self.generation == gen else { return }
                    // 密码框会让 AX 查询短暂失败：安全输入开着就先不报离开，过一会儿再看
                    if IsSecureEventInputEnabled() { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if self.generation == gen { self.evaluate() } } }
                    else { self.onEditing(false) }
                }
                self.leave = w
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.leaveDelay, execute: w)
            }
        }
    }

    private static func copy(_ e: AXUIElement, _ k: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, k as CFString, &v) == .success ? v : nil
    }
    private static func focusedIsText(_ p: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(p)
        AXUIElementSetMessagingTimeout(app, 0.08)
        guard let v = copy(app, kAXFocusedUIElementAttribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return false }
        let e = v as! AXUIElement
        AXUIElementSetMessagingTimeout(e, 0.08)
        func settable(_ k: String) -> Bool {
            var s = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(e, k as CFString, &s) == .success && s.boolValue
        }
        return isText(role: copy(e, kAXRoleAttribute) as? String ?? "", subrole: copy(e, kAXSubroleAttribute) as? String ?? "",
                      enabled: (copy(e, kAXEnabledAttribute) as? NSNumber)?.boolValue, editable: (copy(e, "AXEditable") as? NSNumber)?.boolValue,
                      writable: { settable(kAXSelectedTextRangeAttribute) && settable(kAXValueAttribute) })
    }

    /// 判据照上游：文字控件；或自报可编辑；或网页一类的容器，选区和内容都能写
    static func isText(role: String, subrole: String, enabled: Bool?, editable: Bool?, writable: () -> Bool) -> Bool {
        if enabled == false { return false }
        if ["AXTextField", "AXSecureTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXTextView"].contains(role)
            || ["AXSearchField", "AXSecureTextField"].contains(subrole) { return true }
        if ["AXApplication", "AXWindow", "AXSheet", "AXDrawer", "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXMenuItem",
            "AXMenuBarItem", "AXSlider", "AXImage", "AXToolbar", "AXTabGroup", "AXProgressIndicator", "AXSplitter", "AXGrowArea", "AXColorWell"].contains(role) { return false }
        if editable == true { return true }
        return ["AXWebArea", "AXGroup", "AXGenericElement", "AXStaticText", "AXUnknown", "AXScrollArea", "AXDocument", "AXParagraph", "AXHeading", "AXCell",
                "AXLayoutArea", ""].contains(role) && writable()
    }
}

extension PDHost {
    func startKeyboardWatch() {
        keyboardWatch.onInput = { [weak self] s, n in
            pdQueue.async {
                guard let self, self.kbdInput != s || self.kbdInputs != n else { return }
                self.kbdInput = s; self.kbdInputs = n; self.sendKbd()
            }
        }
        keyboardWatch.onEditing = { [weak self] e in pdQueue.async { self?.setEditing(e) } }
    }
    func setEditing(_ e: Bool?) {
        guard kbdEditing != e else { return }
        kbdEditing = e
        for s in authedSessions() where s.kbdFocus { s.conn.sendJSON(kbdJSON(s)) }
    }
    private func kbdJSON(_ s: Session) -> JSONObject {
        let ime: Any = kbdInput.map { ["id": $0.id, "name": $0.name, "short": $0.short, "count": kbdInputs] as JSONObject } ?? NSNull()
        return ["type": "kbd", "ime": ime, "editing": s.kbdFocus ? (kbdEditing ?? NSNull()) as Any : NSNull()]
    }
    private func sendKbd() { for s in authedSessions() where s.kbdSubscribed { s.conn.sendJSON(kbdJSON(s)) } }

    func kbdSubscribe(_ s: Session, on: Bool, focus: Bool) {
        let first = on && !s.kbdSubscribed
        s.kbdSubscribed = on; s.kbdFocus = on && focus
        refreshKeyboardWatch()
        if first || s.kbdFocus { s.conn.sendJSON(kbdJSON(s)) }
    }
    /// 订阅数变化后调（订阅、退订、断开）
    func refreshKeyboardWatch() {
        let l = authedSessions(), input = l.contains { $0.kbdSubscribed }, focus = l.contains { $0.kbdFocus }
        if !focus { kbdEditing = nil }
        DispatchQueue.main.async { [keyboardWatch] in keyboardWatch.set(input: input, focus: focus) }
    }
    func handleImeNext(_ s: Session, _ o: JSONObject) throws {
        let seq = try checkSeq(o)
        guard let dev = s.deviceId else { return }
        guard s.scopes.contains("input") else { s.error("forbidden", "no input permission", refSeq: seq); return }
        record(dev, "ime", [:])
        injector.nextInputSource()
    }
}
