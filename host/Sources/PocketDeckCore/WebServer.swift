import Foundation
import Network
import CryptoKit
import Security

/// 所有协议状态都在这条串行队列上改。
public let pdQueue = DispatchQueue(label: "me.ariaki.pocketdeck.core")

public enum Route {
    case response(Data)
    case upgrade
}

/// 一条 TCP（可能是 TLS）连接：先读 HTTP 请求头，要么回一个响应后关闭，要么升级成 WebSocket。
public final class WSConn {
    public enum Mode { case http, ws, closing, closed }
    public let id: Int
    public let remoteIP: String
    public var isLoopback: Bool { WSConn.isLoopbackIP(remoteIP) }
    public private(set) var mode: Mode = .http
    public var userInfo: AnyObject?
    public var request: HTTPRequest?

    let nw: NWConnection
    weak var server: WebServer?
    var buffer = Data()
    var decoder = WSDecoder()
    var headerTimer: DispatchWorkItem?

    init(id: Int, nw: NWConnection, server: WebServer) {
        self.id = id; self.nw = nw; self.server = server
        self.remoteIP = WSConn.ip(of: nw.endpoint)
    }

    static func ip(of ep: NWEndpoint) -> String {
        if case let .hostPort(host, _) = ep {
            var s: String
            switch host {
            case .ipv4(let a): s = "\(a)"
            case .ipv6(let a): s = "\(a)"
            case .name(let n, _): s = n
            @unknown default: s = "\(host)"
            }
            if let pct = s.firstIndex(of: "%") { s = String(s[..<pct]) }
            if s.hasPrefix("::ffff:") { s = String(s.dropFirst(7)) }
            return s
        }
        return "\(ep)"
    }

    public static func isLoopbackIP(_ ip: String) -> Bool {
        ip.hasPrefix("127.") || ip == "::1" || ip == "localhost"
    }

    public func send(_ text: String) {
        guard mode == .ws else { return }
        nw.send(content: WSEncoder.text(text), completion: .contentProcessed { _ in })
    }

    public func sendJSON(_ obj: JSONObject) { send(jsonString(obj)) }

    // §12 二进制帧（Touch Bar 画面）：同一时刻最多一帧在途、一帧待发。在途的没被网络栈收走时，
    // 新帧替换待发的那帧，不排队。在 pdQueue 上调用。
    public private(set) var binInFlight = false
    var binPending: Data?
    public var binPendingCount: Int { binPending == nil ? 0 : 1 }
    public private(set) var binSent = 0
    public private(set) var binReplaced = 0

    public func sendBinaryLatest(_ payload: Data) {
        guard mode == .ws else { return }
        if binInFlight {
            if binPending != nil { binReplaced += 1 }
            binPending = payload
            return
        }
        binInFlight = true
        binSent += 1
        nw.send(content: WSEncoder.frame(.binary, payload), completion: .contentProcessed { [weak self] _ in
            pdQueue.async {
                guard let self else { return }
                self.binInFlight = false
                if let next = self.binPending {
                    self.binPending = nil
                    self.sendBinaryLatest(next)
                }
            }
        })
    }

    /// 发 close 帧（带关闭码）后断开；已在关闭中则忽略。
    public func close(code: UInt16, reason: String = "") {
        pdQueue.async { [self] in
            guard mode == .ws || mode == .http else { return }
            if mode == .http { finish(); return }
            mode = .closing
            nw.send(content: WSEncoder.close(code: code, reason: reason), completion: .contentProcessed { [weak self] _ in
                // 给客户端一点时间回 close，再断开
                pdQueue.asyncAfter(deadline: .now() + 1.0) { self?.finish() }
            })
        }
    }

    func finish() {
        guard mode != .closed else { return }
        let wasWS = (mode == .ws || mode == .closing)
        mode = .closed
        headerTimer?.cancel()
        nw.cancel()
        server?.connectionClosed(self, wasWebSocket: wasWS)
    }

    func start() {
        nw.stateUpdateHandler = { [weak self] st in
            switch st {
            case .failed, .cancelled: pdQueue.async { self?.finish() }
            default: break
            }
        }
        nw.start(queue: pdQueue)
        let t = DispatchWorkItem { [weak self] in
            guard let self, self.mode == .http else { return }
            self.finish()
        }
        headerTimer = t
        pdQueue.asyncAfter(deadline: .now() + 15, execute: t)
        receive()
    }

    func receive() {
        nw.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isDone, err in
            guard let self else { return }
            if let d = data, !d.isEmpty { self.ingest(d) }
            if err != nil || isDone { self.finish(); return }
            if self.mode != .closed { self.receive() }
        }
    }

    func ingest(_ d: Data) {
        switch mode {
        case .http:
            buffer.append(d)
            do {
                guard let (req, used) = try HTTPRequest.parse(buffer) else { return }
                let rest = buffer.count > used ? buffer.subdata(in: (buffer.startIndex + used)..<buffer.endIndex) : Data()
                buffer = Data()
                headerTimer?.cancel()
                handleRequest(req, rest: rest)
            } catch {
                respondAndClose(HTTP.text(400, "bad request", secure: server?.secureHeaders ?? true))
            }
        case .ws, .closing:
            for ev in decoder.feed(d) { handleWS(ev) }
        case .closed: break
        }
    }

    func respondAndClose(_ data: Data) {
        nw.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
            pdQueue.async { self?.finish() }
        })
    }

    func handleRequest(_ req: HTTPRequest, rest: Data) {
        request = req
        guard let server else { finish(); return }
        switch server.route(req, self) {
        case .response(let d): respondAndClose(d)
        case .upgrade:
            guard let key = req.header("sec-websocket-key"), req.header("sec-websocket-version") == "13",
                  req.method == "GET" else {
                respondAndClose(HTTP.text(400, "bad websocket handshake")); return
            }
            let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
            let resp = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
            mode = .ws
            nw.send(content: Data(resp.utf8), completion: .contentProcessed { _ in })
            server.webSocketOpened(self)
            if !rest.isEmpty { for ev in decoder.feed(rest) { handleWS(ev) } }
        }
    }

    /// 最后一次收到任何 WebSocket 帧（含控制帧）的单调时间
    public var lastFrameAt = monoSec()

    func handleWS(_ ev: WSEvent) {
        guard mode == .ws || mode == .closing else { return }
        lastFrameAt = monoSec()
        switch ev {
        case .text(let s):
            if mode == .ws { server?.webSocketText(self, s) }
        case .ping(let p):
            nw.send(content: WSEncoder.frame(.pong, p), completion: .contentProcessed { _ in })
        case .pong: break
        case .close(let code, _):
            if mode == .ws {
                // 回同一个关闭码（1005/1006/1015 不能上线）
                let echo: UInt16 = (code == nil || code == 1005 || code == 1006 || code == 1015) ? 1000 : code!
                mode = .closing
                nw.send(content: WSEncoder.close(code: echo), completion: .contentProcessed { [weak self] _ in
                    pdQueue.async { self?.finish() }
                })
            } else {
                finish()
            }
        case .fail(let code, let reason):
            server?.log("ws conn \(id): protocol violation (\(reason)), closing \(code)")
            if mode == .ws {
                server?.webSocketViolation(self, code: code)
                close(code: code, reason: reason)
            } else {
                finish()
            }
        }
    }
}

public protocol WebServerDelegate: AnyObject {
    func route(_ req: HTTPRequest, conn: WSConn, server: WebServer) -> Route
    func wsOpened(_ conn: WSConn)
    func wsText(_ conn: WSConn, _ text: String)
    func wsClosed(_ conn: WSConn)
    func wsViolation(_ conn: WSConn, code: UInt16)
}

public extension WebServerDelegate {
    func wsViolation(_ conn: WSConn, code: UInt16) {}
}

/// 一个监听端口。`tls` 为 nil 时明文。
public final class WebServer {
    public let name: String
    public let port: UInt16
    public weak var delegate: WebServerDelegate?
    public let secureHeaders: Bool
    var identity: SecIdentity?
    /// 握手时附带的链上证书（根证书），见 protocol §9
    var chain: [SecCertificate]
    var listener: NWListener?
    public private(set) var conns: [Int: WSConn] = [:]
    public private(set) var boundHost: String = ""
    static var nextId = 1

    public init(name: String, port: UInt16, identity: SecIdentity?, chain: [SecCertificate] = [], secureHeaders: Bool = true) {
        self.name = name; self.port = port; self.identity = identity; self.chain = chain; self.secureHeaders = secureHeaders
    }

    func log(_ s: String) { PocketDeckCore.log(s) }

    func parameters(host: String) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params: NWParameters
        if let identity {
            let tls = NWProtocolTLS.Options()
            let so = tls.securityProtocolOptions
            let sid = chain.isEmpty ? sec_identity_create(identity)
                : sec_identity_create_with_certificates(identity, chain as CFArray)
            sec_protocol_options_set_local_identity(so, sid!)
            sec_protocol_options_set_min_tls_protocol_version(so, .TLSv12)
            sec_protocol_options_add_tls_application_protocol(so, "http/1.1")
            params = NWParameters(tls: tls, tcp: tcp)
        } else {
            params = NWParameters(tls: nil, tcp: tcp)
        }
        params.allowLocalEndpointReuse = true
        if let ipOpts = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ipOpts.version = .v4
        }
        params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!)
        return params
    }

    /// 绑到 host（"127.0.0.1" 或 "0.0.0.0"）。已在监听则先停。
    public func listen(host: String) throws {
        stopListening()
        let l = try NWListener(using: parameters(host: host))
        l.newConnectionHandler = { [weak self] nw in
            guard let self else { nw.cancel(); return }
            let id = WebServer.nextId; WebServer.nextId += 1
            let c = WSConn(id: id, nw: nw, server: self)
            self.conns[id] = c
            c.start()
        }
        l.stateUpdateHandler = { [weak self, weak l] st in
            guard let self else { return }
            switch st {
            case .ready: self.log("\(self.name): listening on \(host):\(self.port)")
            case .failed(let e): self.log("\(self.name): listener failed on \(host):\(self.port): \(e)")
                // 端口一时占着（刚重启、刚换证书）或网络栈还没好：隔 2 秒再试，别让 Host 活着却没人能连
                pdQueue.asyncAfter(deadline: .now() + 2) { [weak self] in
                    guard let self, let l, self.listener === l else { return }
                    do { try self.listen(host: host) } catch { self.log("\(self.name): listen retry failed: \(error)") }
                }
            default: break
            }
        }
        listener = l
        boundHost = host
        l.start(queue: pdQueue)
    }

    public func stopListening() {
        if let l = listener {
            l.cancel()
            log("\(name): stopped listening on \(boundHost):\(port)")
        }
        listener = nil
        boundHost = ""
    }

    public var isListening: Bool { listener != nil }

    func route(_ req: HTTPRequest, _ c: WSConn) -> Route {
        delegate?.route(req, conn: c, server: self) ?? .response(HTTP.text(404, "not found"))
    }
    func webSocketOpened(_ c: WSConn) { delegate?.wsOpened(c) }
    func webSocketText(_ c: WSConn, _ s: String) { delegate?.wsText(c, s) }
    func webSocketViolation(_ c: WSConn, code: UInt16) { delegate?.wsViolation(c, code: code) }
    func connectionClosed(_ c: WSConn, wasWebSocket: Bool) {
        conns.removeValue(forKey: c.id)
        if wasWebSocket { delegate?.wsClosed(c) }
    }
}
