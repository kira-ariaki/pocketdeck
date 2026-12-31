import AppKit
import CoreImage
import PocketDeckCore

var scopeNames: [String: String] { ["input": ht("keyboard and pointer input"), "shortcut": ht("shortcuts"), "launch": ht("opening apps"), "system": ht("volume, brightness, playback, lock screen")] }

func qrImage(_ text: String, side: CGFloat) -> NSImage? {
    guard let f = CIFilter(name: "CIQRCodeGenerator") else { return nil }
    f.setValue(Data(text.utf8), forKey: "inputMessage")
    f.setValue("M", forKey: "inputCorrectionLevel")
    guard let out = f.outputImage else { return nil }
    // 生成器自带 1 个模块的白边，裁掉：静区全部由外面的白卡留出，两张模块数不同的码黑区就一样大
    let raw = out.cropped(to: out.extent.insetBy(dx: 1, dy: 1))
    let padded = raw.transformed(by: CGAffineTransform(translationX: -raw.extent.minX, y: -raw.extent.minY))
    // 整数倍放大，模块边缘锐利；显示时再按 side 等比缩放
    let scale = max(1, ceil(side * 2 / padded.extent.width))
    let scaled = padded.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    let ctx = CIContext(options: [.useSoftwareRenderer: false])
    guard let cg = ctx.createCGImage(scaled, from: scaled.extent) else { return nil }
    return NSImage(cgImage: cg, size: NSSize(width: side, height: side))
}


func label(_ s: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
    let l = NSTextField(labelWithString: s)
    l.font = .systemFont(ofSize: size, weight: weight)
    l.textColor = color
    l.alignment = .center
    return l
}

/// 配对窗口：一张码（App 链接，protocol §4），下面一行剩余秒数。配对码过期自动换新码。
/// App 从链接里拿到根证书指纹自己校验，手机上不用装证书描述文件。
final class PairWindowController: NSWindowController, NSWindowDelegate {
    let host: PDHost
    let certQR = NSImageView()
    let pairQR = NSImageView()
    let remain: NSTextField = {
        let l = label("", size: 12, color: .secondaryLabelColor)
        l.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        return l
    }()
    var timer: Timer?
    var shownURL = ""

    init(host: PDHost) {
        self.host = host
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 360), styleMask: [.titled, .closable],
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    static func column(_ title: String, _ iv: NSImageView, footer: NSView) -> NSStackView {
        iv.imageScaling = .scaleProportionallyUpOrDown
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.widthAnchor.constraint(equalToConstant: 200).isActive = true
        iv.heightAnchor.constraint(equalToConstant: 200).isActive = true
        // 码本身是白底；外面再包一圈圆角白卡，亮色模式下也看得出边界
        let card = NSView()
        card.wantsLayer = true
        card.layer?.backgroundColor = NSColor.white.cgColor
        card.layer?.cornerRadius = 10
        card.layer?.borderWidth = 1
        card.layer?.borderColor = NSColor.tertiaryLabelColor.cgColor
        card.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(iv)
        NSLayoutConstraint.activate([
            card.widthAnchor.constraint(equalToConstant: 264), card.heightAnchor.constraint(equalToConstant: 264),
            iv.centerXAnchor.constraint(equalTo: card.centerXAnchor), iv.centerYAnchor.constraint(equalTo: card.centerYAnchor),
        ])
        let s = NSStackView(views: [label(title, size: 14, weight: .semibold), card, footer])
        s.orientation = .vertical
        s.alignment = .centerX
        s.spacing = 10
        return s
    }

    static func makeContent(certQR: NSImageView, pairQR: NSImageView, remain: NSTextField)
        -> (view: NSView, certQR: NSImageView, pairQR: NSImageView) {
        let hint = label(ht("Scan with the iPhone camera and open in PocketDeck"), size: 12, color: .secondaryLabelColor)
        let col = column(ht("Pair New Device"), pairQR, footer: remain)
        let s = NSStackView(views: [col, hint])
        s.orientation = .vertical
        s.alignment = .centerX
        s.spacing = 8
        s.edgeInsets = NSEdgeInsets(top: 22, left: 48, bottom: 22, right: 48)
        return (s, certQR, pairQR)
    }

    func build() {
        let v = PairWindowController.makeContent(certQR: certQR, pairQR: pairQR, remain: remain).view
        window?.contentView = v
        window?.setContentSize(v.fittingSize)
    }

    func show() {
        window?.title = ht("Pair New Device")
        build()     // the language may have changed since last time
        refresh(forceNew: true)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.refresh(forceNew: false) }
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func refresh(forceNew: Bool) {
        let link: (url: String, expiresMono: Double)? = pdQueue.sync {
            var l = host.currentAppPairLink()
            if forceNew || l == nil {
                host.newPairCode()
                l = host.currentAppPairLink()
            }
            return l
        }
        guard let link else { return }
        if link.url != shownURL {
            shownURL = link.url
            pairQR.image = qrImage(link.url, side: 200)
        }
        let left = max(0, Int(ceil(link.expiresMono - monoSec())))
        remain.stringValue = ht("New code in {0} s", "\(left)")
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate(); timer = nil
        shownURL = ""
        pdQueue.async { [host] in host.cancelPairCode() }
    }
}

/// 待确认的配对：置顶小窗，设备名、权限、允许 / 拒绝。
final class ConfirmPanel: NSObject {
    let host: PDHost
    var panel: NSPanel?
    var current: PendingPair?

    init(host: PDHost) { self.host = host }

    func update() {
        let first: PendingPair? = pdQueue.sync { host.pending.first }
        if first === current, panel?.isVisible == true { return }
        panel?.orderOut(nil)
        panel = nil
        current = first
        guard let p = first else { return }
        let pn = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 160),
                         styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        pn.title = "PocketDeck"
        pn.level = .floating
        pn.isFloatingPanel = true
        pn.hidesOnDeactivate = false
        pn.isReleasedWhenClosed = false
        pn.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        pn.contentView = ConfirmPanel.makeContent(name: p.name, scopes: p.scopes, target: self,
                                                  allow: #selector(allowTapped), deny: #selector(denyTapped))
        pn.setContentSize(pn.contentView!.fittingSize)
        pn.center()
        pn.orderFrontRegardless()
        panel = pn
    }

    static func makeContent(name: String, scopes: [String], target: AnyObject?, allow: Selector?, deny: Selector?) -> NSView {
        let title = label(ht("“{0}” wants to connect", name), size: 14, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        title.preferredMaxLayoutWidth = 280
        let sc = label(ht("Allows: {0}", scopes.map { scopeNames[$0] ?? $0 }.joined(separator: ht(", "))), size: 12, color: .secondaryLabelColor)
        sc.lineBreakMode = .byWordWrapping
        sc.maximumNumberOfLines = 2
        sc.preferredMaxLayoutWidth = 280
        let denyB = NSButton(title: ht("Deny"), target: target, action: deny)
        denyB.keyEquivalent = "\u{1b}"
        denyB.controlSize = .large
        // 允许：自绘强调色实心按钮。确认框不抢焦点、不是 key window，系统默认按钮的强调色不会显示。
        // 回车不绑定：已配对的设备能注入按键，绑了回车就等于它能替你批准新设备。拒绝绑 Esc。
        let allowB = NSButton(title: "", target: target, action: allow)
        allowB.isBordered = false
        allowB.wantsLayer = true
        allowB.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        allowB.layer?.cornerRadius = 6
        allowB.attributedTitle = NSAttributedString(string: ht("Allow"), attributes: [
            .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 13, weight: .semibold)])
        for b in [denyB, allowB] {
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: 120).isActive = true
        }
        allowB.heightAnchor.constraint(equalToConstant: 30).isActive = true
        let buttons = NSStackView(views: [denyB, allowB])
        buttons.spacing = 12
        let icon = NSImageView(image: NSImage(systemSymbolName: "iphone.gen3", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "iphone", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 40, weight: .light)
        icon.contentTintColor = .labelColor
        let s = NSStackView(views: [icon, title, sc, buttons])
        s.orientation = .vertical
        s.alignment = .centerX
        s.spacing = 12
        s.setCustomSpacing(18, after: sc)
        s.edgeInsets = NSEdgeInsets(top: 22, left: 24, bottom: 22, right: 24)
        s.translatesAutoresizingMaskIntoConstraints = false
        s.widthAnchor.constraint(equalToConstant: 328).isActive = true
        return s
    }

    func resolve(_ approve: Bool) {
        guard let p = current else { return }
        pdQueue.async { [host] in host.resolvePending(approve: approve, which: p) }
        panel?.orderOut(nil); panel = nil; current = nil
    }

    @objc func allowTapped() { resolve(true) }
    @objc func denyTapped() { resolve(false) }
}

/// 菜单栏。
final class MenuBarUI: NSObject, NSMenuDelegate {
    let host: PDHost
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    /// PD_PAIRING=1
    let showsPairing: Bool
    lazy var pairWindow = PairWindowController(host: host)
    lazy var confirm = ConfirmPanel(host: host)

    init(host: PDHost, showsPairing: Bool) {
        self.host = host
        self.showsPairing = showsPairing
        super.init()
        let img = NSImage(systemSymbolName: "rectangle.and.hand.point.up.left", accessibilityDescription: "PocketDeck")
            ?? NSImage(systemSymbolName: "hand.point.up.left", accessibilityDescription: "PocketDeck")
        img?.isTemplate = true
        item.button?.image = img
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        host.observers.append { [weak self] e in
            DispatchQueue.main.async { self?.handle(e) }
        }
        log("menu bar ready")
    }

    func handle(_ e: HostEvent) {
        switch e {
        case .pairPending, .pairResolved:
            confirm.update()
            if e == .pairPending, pairWindow.window?.isVisible == true { pairWindow.close() }
        default: break
        }
    }

    struct Snapshot { let lan: Bool; let ax: Bool; let devices: [(id: String, name: String, lastSeen: Int64, online: Bool)] }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let snap: Snapshot = pdQueue.sync {
            Snapshot(lan: host.lan, ax: host.axTrusted, devices: host.devices.devices.map {
                (id: $0.deviceId, name: $0.name, lastSeen: $0.lastSeen, online: host.isOnline($0.deviceId))
            })
        }
        menu.removeAllItems()
        if showsPairing { addPairingItems(menu, snap) }
        if snap.ax {
            let ax = NSMenuItem(title: ht("Accessibility: Granted"), action: nil, keyEquivalent: "")
            ax.isEnabled = false
            menu.addItem(ax)
        } else {
            let ax = NSMenuItem(title: ht("Accessibility: Grant Access…"), action: #selector(openAX), keyEquivalent: "")
            ax.target = self
            menu.addItem(ax)
        }
        menu.addItem(.separator())
        let q = NSMenuItem(title: ht("Quit"), action: #selector(quit), keyEquivalent: "q")
        q.target = self
        menu.addItem(q)
    }

    private func addPairingItems(_ menu: NSMenu, _ snap: Snapshot) {
        let lan = NSMenuItem(title: ht("Local Network Access"), action: #selector(toggleLan), keyEquivalent: "")
        lan.target = self
        lan.state = snap.lan ? .on : .off
        menu.addItem(lan)
        let pair = NSMenuItem(title: ht("Pair New Device…"), action: #selector(openPair), keyEquivalent: "")
        pair.target = self
        pair.isEnabled = snap.lan
        menu.addItem(pair)
        if !snap.lan {
            let why = NSMenuItem(title: ht("Turn on Local Network Access to pair"), action: nil, keyEquivalent: "")
            why.isEnabled = false
            why.indentationLevel = 1
            menu.addItem(why)
        }
        let devItem = NSMenuItem(title: ht("Paired Devices"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        sub.autoenablesItems = false
        if snap.devices.isEmpty {
            let none = NSMenuItem(title: ht("No Paired Devices"), action: nil, keyEquivalent: "")
            none.isEnabled = false
            sub.addItem(none)
        }
        for dev in snap.devices {
            // 同名设备（几台都叫「iPhone」）靠最后在线时间和 id 尾号区分
            let seen = deviceSeenText(online: dev.online, lastSeenMs: dev.lastSeen, nowMs: nowMs())
            let d = NSMenuItem(title: "\(dev.name)  ·  \(seen)", action: nil, keyEquivalent: "")
            let dm = NSMenu()
            let info = NSMenuItem(title: ht("ID ends in {0}", String(dev.id.suffix(4))), action: nil, keyEquivalent: "")
            info.isEnabled = false
            dm.addItem(info)
            let rv = NSMenuItem(title: ht("Revoke…"), action: #selector(revoke(_:)), keyEquivalent: "")
            rv.target = self
            rv.representedObject = [dev.id, dev.name, seen]
            dm.addItem(rv)
            d.submenu = dm
            sub.addItem(d)
        }
        devItem.submenu = sub
        menu.addItem(devItem)
        menu.addItem(.separator())
    }

    @objc func toggleLan() { pdQueue.async { [host] in host.setLan(!host.lan) } }
    @objc func openPair() { pairWindow.show() }
    @objc func revoke(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? [String], v.count == 3 else { return }
        let a = NSAlert()
        a.messageText = ht("Revoke “{0}”?", v[1])
        a.informativeText = ht("{0}, ID ends in {1}. It disconnects at once and has to be paired again.", v[2], String(v[0].suffix(4)))
        a.addButton(withTitle: ht("Revoke"))
        a.addButton(withTitle: ht("Cancel"))
        a.buttons.first?.hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let id = v[0]
        pdQueue.async { [host] in host.revoke(id) }
    }
    @objc func openAX() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(u)
        }
    }
    @objc func quit() { pdQueue.async { [host] in host.shutdown(reason: "menu quit") } }
}

/// 开发用：把配对窗口与确认框渲染成 PNG，不上屏（`PocketDeck ui-preview <目录>`）。
func renderPreview(to dir: String) -> Int32 {
    _ = NSApplication.shared
    var ok = true
    for (appearanceName, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
        let ap = NSAppearance(named: appearanceName)!
        ap.performAsCurrentDrawingAppearance {
            ok = renderPreviewOne(dir: dir, suffix: suffix, appearance: ap) && ok
        }
    }
    print(ok ? "wrote previews to \(dir)" : "render failed")
    return ok ? 0 : 1
}

func renderPreviewOne(dir: String, suffix: String, appearance: NSAppearance) -> Bool {
    func save(_ content: NSView, _ name: String) -> Bool {
        // 预览里补一层窗口底色（真实窗口的底色由窗口框架画，不在 contentView 里）
        let bg = NSBox()
        bg.boxType = .custom
        bg.borderWidth = 0
        bg.fillColor = .windowBackgroundColor
        bg.contentViewMargins = .zero
        bg.contentView = content
        let w = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        w.appearance = appearance
        w.contentView = bg
        bg.layoutSubtreeIfNeeded()
        w.setContentSize(content.fittingSize)
        bg.layoutSubtreeIfNeeded()
        let v = w.contentView!
        guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return false }
        v.cacheDisplay(in: v.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))) != nil
    }
    let pw = PairWindowController.makeContent(certQR: NSImageView(), pairQR: NSImageView(),
                                              remain: label(ht("New code in {0} s", "118"), size: 12, color: .secondaryLabelColor))
    pw.pairQR.image = qrImage("pocketdeck://pair?h=192.0.2.10:8470&c=" + String(repeating: "a", count: 26)
                              + "&fp=" + String(repeating: "0", count: 64), side: 200)
    let c = ConfirmPanel.makeContent(name: "My iPhone", scopes: defaultScopes, target: nil, allow: nil, deny: nil)
    return save(pw.view, "pair-window-\(suffix).png") && save(c, "confirm-panel-\(suffix).png")
}
