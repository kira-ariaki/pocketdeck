import Foundation
import CoreGraphics
import ImageIO
import IOSurface

// §12 Touch Bar：DFRFoundation 私有接口建虚拟 Touch Bar，画面经 WSS 二进制帧（TBF1 + PNG）发给订阅连接，点按回注。
// 签名与坑见 skill macos-dfr-touchbar；照搬 duo-app mac/DuoMirror/main.swift 的 startTouchBar / barPNG / barTouch。

typealias TBCreateFn = @convention(c) (Int32) -> UnsafeMutableRawPointer?
typealias TBGetBarFn = @convention(c) (UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer?
typealias TBStreamFn = @convention(c) (UnsafeMutableRawPointer?, Int64, DispatchQueue?,
                                       @convention(block) (Int32, UInt64, IOSurfaceRef?, UnsafeMutableRawPointer?) -> Void)
                                       -> UnsafeMutableRawPointer?
typealias TBPostFn = @convention(c) (UnsafeMutableRawPointer?, Int32, Double, Double) -> Void
typealias TBCGStartFn = @convention(c) (UnsafeMutableRawPointer?) -> Int32

let touchBarWidth = 2170
let touchBarHeight = 60
let touchBarMagic = Data("TBF1".utf8)
/// 亮像素：R/G/B 任一通道 ≥ 16（0…255）
let touchBarLitThreshold: UInt8 = 16

// DFR 回调是私有框架调的 C block：里面不能捕获任何 Swift 上下文（连 [weak self] 都会 SIGTRAP），只碰文件级全局。
private var gTBSim: UnsafeMutableRawPointer?
private var gTBPost: TBPostFn?
private var gTBStream: UnsafeMutableRawPointer?
private let gTBQueue = DispatchQueue(label: "me.ariaki.pocketdeck.touchbar")
private weak var gTBHost: PDHost?

private func tbSurfaceFrame(_ s: IOSurfaceRef) {
    guard let (png, lit) = touchBarEncodeSurface(s) else { return }
    pdQueue.async { gTBHost?.touchBarFrame(png: png, lit: lit) }
}

/// Touch Bar 子系统状态（PDHost.tb）。只在 pdQueue 上改。
final class TouchBarState {
    /// off / starting / live / failed（§11 ctl touchbar）
    var state = "off"
    var error: String?
    var frames = 0
    var lastPNG: Data?
    var lastLit: Int?
    var blackFrames = 0
    var fakeTimer: DispatchSourceTimer?
    var fakeSeq = 0
    var loggedRecordSkip = false
}

extension PDHost {
    func touchBarSubscribers() -> [Session] { authedSessions().filter { $0.tbSubscribed } }

    // MARK: 订阅

    func touchBarSubscribe(_ s: Session, on: Bool) {
        s.tbSubscribed = on
        log("touchbar: ws conn \(s.conn.id) device \(s.deviceId ?? "-") subscribe on=\(on)")
        if on {
            ensureTouchBarSource()
            if tb.state == "live" {
                s.conn.sendJSON(["type": "touchbar.status", "state": "live"])
            } else if tb.state == "failed" {
                s.conn.sendJSON(["type": "touchbar.status", "state": "failed", "error": tb.error ?? "unknown"])
            }
            // §12 订阅成功后立刻补发最后一帧（没有帧就不发）
            if let png = tb.lastPNG { sendTouchBarFrame(s, png) }
        } else {
            s.conn.binPending = nil      // 停发：还没交给网络栈的那帧也不发了
        }
        updateFakeTimer()
    }

    /// 断开 / 撤销时调用（endSession 里）：等同 on:false。
    func touchBarSessionEnded(_ s: Session) {
        guard s.tbSubscribed else { return }
        s.tbSubscribed = false
        updateFakeTimer()
    }

    func sendTouchBarFrame(_ s: Session, _ png: Data) {
        var d = touchBarMagic
        d.append(png)
        s.conn.sendBinaryLatest(d)
    }

    /// 画面来源：PD_TB_FAKE 假画面 / record 模式不建 / 否则建 DFR 模拟器（第一个订阅才建，之后一直留）。
    func ensureTouchBarSource() {
        if config.tbFake {
            if tb.state == "off" { tb.state = "starting"; log("touchbar: fake source (PD_TB_FAKE=1)") }
            return
        }
        if injectorMode == "record" {
            if !tb.loggedRecordSkip { tb.loggedRecordSkip = true; log("touchbar: record injector, simulator not created") }
            return
        }
        guard tb.state == "off" else { return }
        startTouchBarSimulator()
    }

    func startTouchBarSimulator() {
        tb.state = "starting"
        gTBHost = self
        guard let h = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/Versions/A/DFRFoundation", RTLD_NOW) else {
            touchBarFailed("DFRFoundation dlopen failed"); return
        }
        let names = ["DFRTouchBarSimulatorCreate", "DFRTouchBarSimulatorGetTouchBar",
                     "DFRTouchBarSimulatorPostEventWithMouseActivity", "DFRTouchBarCreateDisplayStream"]
        var syms: [UnsafeMutableRawPointer] = []
        for n in names {
            guard let p = dlsym(h, n) else { touchBarFailed("symbol missing: \(n)"); return }
            syms.append(p)
        }
        guard let startSym = dlsym(dlopen(nil, RTLD_NOW), "CGDisplayStreamStart") else {
            touchBarFailed("symbol missing: CGDisplayStreamStart"); return
        }
        guard let sim = unsafeBitCast(syms[0], to: TBCreateFn.self)(1) else { touchBarFailed("simulator nil"); return }
        _ = Unmanaged<AnyObject>.fromOpaque(sim).retain()   // ARC 看不见它，不手动 retain 输入那条路会悄悄失效
        guard let bar = unsafeBitCast(syms[1], to: TBGetBarFn.self)(sim) else { touchBarFailed("touchbar nil"); return }
        gTBSim = sim
        gTBPost = unsafeBitCast(syms[2], to: TBPostFn.self)
        guard let stream = unsafeBitCast(syms[3], to: TBStreamFn.self)(bar, 0, gTBQueue, { _, _, surface, _ in
            guard let surface else { return }
            tbSurfaceFrame(surface)
        }) else { touchBarFailed("display stream nil"); return }
        gTBStream = stream
        let rc = unsafeBitCast(startSym, to: TBCGStartFn.self)(stream)
        log("touchbar: simulator created, stream rc=\(rc)")
        if rc != 0 { touchBarFailed("CGDisplayStreamStart rc=\(rc)") }
    }

    func touchBarFailed(_ reason: String) {
        tb.state = "failed"
        tb.error = reason
        log("touchbar: failed: \(reason)")
        for s in touchBarSubscribers() {
            s.conn.sendJSON(["type": "touchbar.status", "state": "failed", "error": reason])
        }
    }

    /// 来一帧（真模拟器或假画面，同一条路径）。
    func touchBarFrame(png: Data, lit: Int) {
        tb.frames += 1
        tb.lastPNG = png
        tb.lastLit = lit
        if lit == 0 {
            tb.blackFrames += 1
            if tb.blackFrames <= 3 || tb.blackFrames % 100 == 0 { log("touchbar: black frame (#\(tb.frames), \(tb.blackFrames) black so far)") }
        }
        if tb.frames <= 3 || tb.frames % 200 == 0 { log("touchbar: frame #\(tb.frames) \(png.count)B lit=\(lit)") }
        let subs = touchBarSubscribers()
        if tb.state != "live" {
            tb.state = "live"
            tb.error = nil
            log("touchbar: live")
            for s in subs { s.conn.sendJSON(["type": "touchbar.status", "state": "live"]) }
        }
        for s in subs { sendTouchBarFrame(s, png) }
    }

    // MARK: 假画面（PD_TB_FAKE=1）

    /// 有订阅时每 500 ms 出一帧，没订阅时停（最后一帧留着补发用）。
    func updateFakeTimer() {
        guard config.tbFake else { return }
        let want = !touchBarSubscribers().isEmpty
        if want && tb.fakeTimer == nil {
            let t = DispatchSource.makeTimerSource(queue: pdQueue)
            t.schedule(deadline: .now() + 0.5, repeating: 0.5)
            t.setEventHandler { [weak self] in self?.fakeTouchBarTick() }
            t.resume()
            tb.fakeTimer = t
        } else if !want, let t = tb.fakeTimer {
            t.cancel()
            tb.fakeTimer = nil
        }
    }

    func fakeTouchBarTick() {
        tb.fakeSeq += 1
        let (png, lit) = touchBarFakeFrame(seq: tb.fakeSeq)
        touchBarFrame(png: png, lit: lit)
    }

    // MARK: 点按

    func handleTouchBarTouch(_ s: Session, _ o: JSONObject) throws {
        let seq = try checkSeq(o)
        let rx = try reqNumber(o, "x"), ry = try reqNumber(o, "y")
        let down = try reqBool(o, "down")
        guard let dev = s.deviceId else { return }
        guard s.scopes.contains("input") else { s.error("forbidden", "no input permission", refSeq: seq); return }
        let x = min(max(rx, 0), Double(touchBarWidth)), y = min(max(ry, 0), Double(touchBarHeight))
        s.tbLast = (x, y, down)
        record(dev, "touchbar", ["x": x, "y": y, "down": down])
        postTouchBar(x: x, y: y, down: down)
    }

    /// 模拟器收逻辑点：像素坐标乘 0.5。record 模式或没建模拟器时不发。
    func postTouchBar(x: Double, y: Double, down: Bool) {
        guard injectorMode == "post", let sim = gTBSim, let post = gTBPost else { return }
        post(sim, down ? 1 : 2, x * 0.5, y * 0.5)
    }

    /// §12 释放：最后一次点按是 down:true 时补一次 down:false（坐标用最后一次的）。
    func touchBarRelease(_ s: Session, reason: String) {
        guard let last = s.tbLast, last.down, let dev = s.deviceId else { return }
        s.tbLast = (last.x, last.y, false)
        record(dev, "touchbar", ["x": last.x, "y": last.y, "down": false, "release": true])
        postTouchBar(x: last.x, y: last.y, down: false)
        log("touchbar: release \(dev) at (\(last.x),\(last.y)) (\(reason))")
    }

    // MARK: 控制口

    func touchBarStatusJSON() -> JSONObject {
        let subs = touchBarSubscribers()
        let queues: [JSONObject] = subs.map { s in
            ["conn": s.conn.id, "device": s.deviceId ?? NSNull(), "pending": s.conn.binPendingCount,
             "in_flight": s.conn.binInFlight, "sent": s.conn.binSent, "replaced": s.conn.binReplaced]
        }
        return ["ok": true, "state": tb.state, "frames": tb.frames,
                "last_bytes": tb.lastPNG.map { $0.count } ?? NSNull(), "lit": tb.lastLit ?? NSNull(),
                "subscribers": subs.count, "error": tb.error ?? NSNull(), "fake": config.tbFake, "queues": queues]
    }
}

// MARK: 编码

/// IOSurface（BGRA）→ PNG，同时数亮像素。照 DuoMirror barPNG。
func touchBarEncodeSurface(_ s: IOSurfaceRef) -> (Data, Int)? {
    IOSurfaceLock(s, .readOnly, nil); defer { IOSurfaceUnlock(s, .readOnly, nil) }
    let w = IOSurfaceGetWidth(s), h = IOSurfaceGetHeight(s), bpr = IOSurfaceGetBytesPerRow(s)
    let base = IOSurfaceGetBaseAddress(s)
    let p = base.assumingMemoryBound(to: UInt8.self)
    var lit = 0
    for y in 0..<h {
        let row = p + y * bpr
        for x in 0..<w {
            let q = row + x * 4
            if q[0] >= touchBarLitThreshold || q[1] >= touchBarLitThreshold || q[2] >= touchBarLitThreshold { lit += 1 }
        }
    }
    guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr, space: cs,
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
          let img = ctx.makeImage() else { return nil }
    let out = NSMutableData()
    guard let d = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(d, img, nil)
    return CGImageDestinationFinalize(d) ? (out as Data, lit) : nil
}

private let tbDigits: [[String]] = [
    ["111", "101", "101", "101", "111"], ["010", "110", "010", "010", "111"], ["111", "001", "111", "100", "111"],
    ["111", "001", "111", "001", "111"], ["101", "101", "111", "001", "001"], ["111", "100", "111", "001", "111"],
    ["111", "100", "111", "101", "111"], ["111", "001", "001", "001", "001"], ["111", "101", "111", "101", "111"],
    ["111", "101", "111", "001", "111"],
]

/// §12 测试画面：2170×60，左半白、右半黑，左上角黑字写序号。
/// PNG 用不压缩的 deflate 存储块（约 390 KB）：比真画面大，慢消费者测试才压得出背压。
func touchBarFakeFrame(seq: Int) -> (Data, Int) {
    let w = touchBarWidth, h = touchBarHeight, half = w / 2
    let rowLen = 1 + w * 3
    var raw = [UInt8](repeating: 0, count: rowLen * h)
    for y in 0..<h {
        let r = y * rowLen
        for x in 0..<half { let i = r + 1 + x * 3; raw[i] = 255; raw[i + 1] = 255; raw[i + 2] = 255 }
    }
    let scale = 6, ox = 12, oy = 15
    for (k, ch) in String(seq).enumerated() {
        guard let dv = ch.wholeNumberValue else { continue }
        for (gy, line) in tbDigits[dv].enumerated() {
            for (gx, bit) in line.enumerated() where bit == "1" {
                for yy in 0..<scale {
                    for xx in 0..<scale {
                        let px = ox + k * 4 * scale + gx * scale + xx, py = oy + gy * scale + yy
                        guard px < half, py < h else { continue }
                        let i = py * rowLen + 1 + px * 3
                        raw[i] = 0; raw[i + 1] = 0; raw[i + 2] = 0
                    }
                }
            }
        }
    }
    var lit = 0
    for y in 0..<h {
        let r = y * rowLen
        for x in 0..<w {
            let i = r + 1 + x * 3
            if raw[i] >= touchBarLitThreshold || raw[i + 1] >= touchBarLitThreshold || raw[i + 2] >= touchBarLitThreshold { lit += 1 }
        }
    }
    return (pngStored(width: w, height: h, raw: raw), lit)
}

/// RGB8 PNG，IDAT 用 zlib 存储块（不压缩）。raw 每行以过滤字节 0 开头。
func pngStored(width: Int, height: Int, raw: [UInt8]) -> Data {
    func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
    func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
        let t = Array(type.utf8)
        return be32(UInt32(body.count)) + t + body + be32(crc32(t + body))
    }
    var z: [UInt8] = [0x78, 0x01]
    var off = 0
    while off < raw.count || raw.isEmpty {
        let n = min(65535, raw.count - off)
        let last = off + n >= raw.count
        z.append(last ? 1 : 0)
        z.append(UInt8(n & 0xFF)); z.append(UInt8(n >> 8))
        z.append(UInt8(~n & 0xFF)); z.append(UInt8((~n >> 8) & 0xFF))
        z.append(contentsOf: raw[off..<(off + n)])
        off += n
        if last { break }
    }
    var a: UInt32 = 1, b: UInt32 = 0
    for v in raw { a = (a + UInt32(v)) % 65521; b = (b + a) % 65521 }
    z += be32((b << 16) | a)
    let ihdr = be32(UInt32(width)) + be32(UInt32(height)) + [8, 2, 0, 0, 0]
    var out: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    out += chunk("IHDR", ihdr)
    out += chunk("IDAT", z)
    out += chunk("IEND", [])
    return Data(out)
}

private let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
    var c = UInt32(n)
    for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
    return c
}

func crc32(_ bytes: [UInt8]) -> UInt32 {
    var c: UInt32 = 0xFFFFFFFF
    for b in bytes { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
    return c ^ 0xFFFFFFFF
}
