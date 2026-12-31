import Foundation

public struct DeviceRecord {
    public var deviceId: String
    public var name: String
    public var tokenSHA256: String
    public var scopes: [String]
    public var created: Int64
    public var lastSeen: Int64
    /// 本机壳（`pair.local` 发的）。旧 devices.json 没有这个字段，读成 false；false 时也不写出去。
    public var local = false

    public var json: JSONObject {
        var o: JSONObject = ["device_id": deviceId, "name": name, "token_sha256": tokenSHA256, "scopes": scopes,
                             "created": created, "last_seen": lastSeen]
        if local { o["local"] = true }
        return o
    }

    /// 不含令牌哈希，给控制口与菜单用。
    public var publicJSON: JSONObject {
        var o: JSONObject = ["device_id": deviceId, "name": name, "scopes": scopes, "created": created, "last_seen": lastSeen]
        if local { o["local"] = true }
        return o
    }

    init?(_ o: JSONObject) {
        guard let id = o["device_id"] as? String, let h = o["token_sha256"] as? String else { return nil }
        deviceId = id
        name = o["name"] as? String ?? ""
        tokenSHA256 = h.lowercased()
        scopes = o["scopes"] as? [String] ?? []
        created = Int64(jsonNumber(o["created"]) ?? 0)
        lastSeen = Int64(jsonNumber(o["last_seen"]) ?? 0)
        local = jsonBool(o["local"]) ?? false
    }

    public init(deviceId: String, name: String, tokenSHA256: String, scopes: [String], created: Int64, lastSeen: Int64) {
        self.deviceId = deviceId; self.name = name; self.tokenSHA256 = tokenSHA256
        self.scopes = scopes; self.created = created; self.lastSeen = lastSeen
    }
}

/// 菜单「已配对设备」里每台后面那句：在线 / x 分钟前 / x 小时前 / x 天前
public func deviceSeenText(online: Bool, lastSeenMs: Int64, nowMs: Int64) -> String {
    if online { return ht("online") }
    if lastSeenMs <= 0 { return ht("never connected") }
    let min = max(0, (nowMs - lastSeenMs) / 60_000)
    if min < 1 { return ht("online just now") }
    if min < 60 { return ht("online {0} min ago", "\(min)") }
    if min < 60 * 24 { return ht("online {0} h ago", "\(min / 60)") }
    return ht("online {0} d ago", "\(min / 60 / 24)")
}

/// §4 设备库：devices.json（0600），JSON 数组。
public final class DeviceStore {
    public let url: URL
    public private(set) var devices: [DeviceRecord] = []

    public init(url: URL) {
        self.url = url
        load()
    }

    public func load() {
        guard let d = try? Data(contentsOf: url) else { devices = []; return }
        guard let arr = (try? JSONSerialization.jsonObject(with: d)) as? [JSONObject] else {
            log("devices: \(url.lastPathComponent) unreadable, treating as empty")
            devices = []; return
        }
        devices = arr.compactMap(DeviceRecord.init)
        log("devices: loaded \(devices.count) paired device(s)")
    }

    public func save() {
        let arr = devices.map { $0.json }
        guard let d = try? JSONSerialization.data(withJSONObject: arr, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return }
        do { try writeFileAtomic(d, to: url, mode: 0o600) } catch { log("devices: save failed: \(error)") }
    }

    public func find(_ id: String) -> DeviceRecord? { devices.first { $0.deviceId == id } }

    public func add(_ r: DeviceRecord) { devices.removeAll { $0.deviceId == r.deviceId }; devices.append(r); save() }

    @discardableResult
    public func remove(_ id: String) -> Bool {
        let n = devices.count
        devices.removeAll { $0.deviceId == id }
        if devices.count != n { save(); return true }
        return false
    }

    public func touch(_ id: String, at t: Int64) {
        guard let i = devices.firstIndex(where: { $0.deviceId == id }) else { return }
        devices[i].lastSeen = t
        save()
    }

    /// 常量时间比对令牌。设备不存在时也做一次同样长度的比较。
    public func verify(deviceId: String?, token: String) -> DeviceRecord? {
        let h = Array(sha256Hex(token).utf8)
        let rec = deviceId.flatMap { find($0) }
        let stored = Array((rec?.tokenSHA256 ?? String(repeating: "0", count: 64)).utf8)
        let eq = constantTimeEqual(h, stored)
        return (rec != nil && eq) ? rec : nil
    }
}

public let defaultFavorites = ["com.apple.finder", "com.apple.Safari", "com.apple.Terminal", "com.google.Chrome",
                               "com.microsoft.VSCode", "com.apple.Notes", "com.apple.Music",
                               "com.apple.systempreferences", "com.apple.ActivityMonitor"]

/// §9.1 settings.json。
public final class SettingsStore {
    public let url: URL
    public var lan = false
    public var favorites = defaultFavorites
    var extra: JSONObject = [:]

    public init(url: URL) {
        self.url = url
        if let d = try? Data(contentsOf: url), let o = (try? JSONSerialization.jsonObject(with: d)) as? JSONObject {
            extra = o
            lan = jsonBool(o["lan"]) ?? false
            if let f = o["favorites"] as? [String] { favorites = f }
        }
    }

    public func save() {
        var o = extra
        o["lan"] = lan
        o["favorites"] = favorites
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return }
        do { try writeFileAtomic(d, to: url, mode: 0o600) } catch { log("settings: save failed: \(error)") }
    }
}
