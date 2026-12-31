// 配对信息存钥匙串：kSecClassGenericPassword，service me.ariaki.pocketdeck，值是一段 JSON。
// 单测用 MemoryCredentialStore，不碰真钥匙串。
import Foundation
import Security

struct Credentials: Codable, Equatable, Sendable {
    var host: String          // "ip:port"
    var fp: String?           // 根证书指纹；nil = 系统信任
    var deviceID: String
    var token: String
    var hostName: String?

    enum CodingKeys: String, CodingKey {
        case host, fp, token
        case deviceID = "device_id"
        case hostName = "host_name"
    }
}

protocol CredentialStore: AnyObject {
    func load() -> Credentials?
    func save(_ c: Credentials)
    func clear()
}

final class MemoryCredentialStore: CredentialStore {
    var value: Credentials?
    init(_ v: Credentials? = nil) { value = v }
    func load() -> Credentials? { value }
    func save(_ c: Credentials) { value = c }
    func clear() { value = nil }
}

final class KeychainCredentialStore: CredentialStore {
    let service: String
    let account: String
    init(service: String = "me.ariaki.pocketdeck", account: String = "host") {
        self.service = service; self.account = account
    }

    private var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    func load() -> Credentials? {
        var q = baseQuery
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return try? JSONDecoder().decode(Credentials.self, from: d)
    }

    func save(_ c: Credentials) {
        guard let d = try? JSONEncoder().encode(c) else { return }
        let upd: [String: Any] = [kSecValueData as String: d]
        let st = SecItemUpdate(baseQuery as CFDictionary, upd as CFDictionary)
        if st == errSecItemNotFound {
            var q = baseQuery
            q[kSecValueData as String] = d
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(q as CFDictionary, nil)
        }
    }

    func clear() { SecItemDelete(baseQuery as CFDictionary) }
}
