// 证书指纹校验（protocol.md §4、§9）：在服务端发来的链里找 DER 的 SHA-256 == fp 的证书，
// 当作唯一锚点评估服务器证书；主机名用 SSL 策略按 IP/名字校验。找不到或评估失败 = 拒连，绝不降级。
import Foundation
import Security
import CryptoKit

enum Pinning {
    static func sha256Hex(_ d: Data) -> String {
        SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }

    /// 链里指纹等于 fp 的那张证书
    static func anchor(in trust: SecTrust, fp: String) -> SecCertificate? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate] else { return nil }
        let want = fp.lowercased()
        return chain.first { sha256Hex(SecCertificateCopyData($0) as Data) == want }
    }

    /// true = 可信。fp 必须是 64 位 hex；host 是去掉端口的主机名或 IP。
    static func evaluate(_ trust: SecTrust, fp: String, host: String) -> Bool {
        guard let a = anchor(in: trust, fp: fp) else { return false }
        let policy = SecPolicyCreateSSL(true, host as CFString)
        guard SecTrustSetPolicies(trust, policy) == errSecSuccess,
              SecTrustSetAnchorCertificates(trust, [a] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess else { return false }
        var err: CFError?
        return SecTrustEvaluateWithError(trust, &err)
    }

    enum Decision { case accept(SecTrust), reject, systemDefault }

    /// URLSession 挑战的决策：没有 fp 走系统默认；有 fp 只认指纹锚点
    static func decide(_ challenge: URLAuthenticationChallenge, fp: String?, host: String) -> Decision {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else { return .systemDefault }
        guard let fp else { return .systemDefault }
        guard let trust = challenge.protectionSpace.serverTrust else { return .reject }
        return evaluate(trust, fp: fp, host: host) ? .accept(trust) : .reject
    }
}

/// URLSession 委托：只做证书挑战与 WebSocket 关闭码转发。
final class PinningDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    let fp: String?
    let host: String
    var onOpen: (() -> Void)?
    var onClose: ((Int?) -> Void)?
    init(fp: String?, host: String) { self.fp = fp; self.host = host }

    private func handle(_ challenge: URLAuthenticationChallenge,
                        _ done: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        switch Pinning.decide(challenge, fp: fp, host: host) {
        case .accept(let t): done(.useCredential, URLCredential(trust: t))
        case .reject: done(.cancelAuthenticationChallenge, nil)
        case .systemDefault: done(.performDefaultHandling, nil)
        }
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handle(challenge, completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        handle(challenge, completionHandler)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        onOpen?()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        onClose?(closeCode.rawValue)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let code = (task as? URLSessionWebSocketTask)?.closeCode.rawValue
        onClose?(code == 0 ? nil : code)
    }
}
