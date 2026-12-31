import Foundation

/// §11.0 环境变量。
public struct Config {
    public var dataDir: URL
    public var port: UInt16
    public var certPort: UInt16
    public var resourcesDir: URL
    public var injector: String
    public var lanOverride: Bool?
    public var pairCodeSec: Double
    public var pairConfirmSec: Double
    public var leaseIdleSec: Double
    public var dedupSec: Double
    public var idleSec: Double
    public var noUI: Bool
    /// §12 PD_TB_FAKE=1：不建模拟器，每 500 ms 生成测试画面
    public var tbFake: Bool = false
    /// PD_POINTER_EXCLUDE：指针不许进的显示器（UUID 或 CGDirectDisplayID），不设 = 不限制
    public var pointerExclude: String? = nil
    /// PD_NO_RTC=1：这台机器没有实时时钟，刚开机时间可能差几年。根证书的有效期不按当时的钟算（§9）
    public var noRTC = false
    /// PD_AYN_KEY=1：接 Thor 的 AYN 键（§15）
    public var aynKey = false
    /// PD_PAD=1：手柄可以控制指针（§16），要内核 thor-pad=4
    public var pad = false

    /// PD_PAIRING=1: show network access and device pairing in the menu. Off while no phone app is published
    public var pairing = false

    /// PD_TELEMETRY_FILE：从这个文件读 thor_telemetry 结构体，代替 sysctl（测试用）
    public var telemetryFile: String? = nil

    public var tlsDir: URL { dataDir.appendingPathComponent("tls") }
    public var controlSocket: URL { dataDir.appendingPathComponent("control.sock") }
    public var devicesFile: URL { dataDir.appendingPathComponent("devices.json") }
    public var settingsFile: URL { dataDir.appendingPathComponent("settings.json") }
    public var userPanelsDir: URL { dataDir.appendingPathComponent("panels") }
    public var logFile: URL { dataDir.appendingPathComponent("pocketdeck.log") }
    public var keycodesFile: URL { resourcesDir.appendingPathComponent("keycodes.json") }
    public var builtinPanelsDir: URL { resourcesDir.appendingPathComponent("panels") }

    public static func defaultDataDir() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PocketDeck")
    }

    public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Config {
        func dbl(_ k: String, _ d: Double) -> Double {
            if let s = env[k], let v = Double(s), v > 0 { return v }
            return d
        }
        func port(_ k: String, _ d: UInt16) -> UInt16 {
            if let s = env[k], let v = UInt16(s), v > 0 { return v }
            return d
        }
        let data = env["PD_DATA_DIR"].map { URL(fileURLWithPath: $0) } ?? defaultDataDir()
        let res = Bundle.main.resourceURL ?? URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        var lan: Bool? = nil
        if let s = env["PD_LAN"] { lan = (s == "1") ? true : (s == "0" ? false : nil) }
        let inj = env["PD_INJECTOR"] == "record" ? "record" : "post"
        var c = Config(dataDir: data, port: port("PD_PORT", 8470), certPort: port("PD_CERT_PORT", 8469),
                      resourcesDir: res, injector: inj, lanOverride: lan,
                      pairCodeSec: dbl("PD_PAIR_CODE_SEC", 120), pairConfirmSec: dbl("PD_PAIR_CONFIRM_SEC", 60),
                      leaseIdleSec: dbl("PD_LEASE_IDLE_SEC", 5), dedupSec: dbl("PD_DEDUP_SEC", 60), idleSec: dbl("PD_IDLE_SEC", 6),
                      noUI: env["PD_NO_UI"] == "1")
        c.tbFake = env["PD_TB_FAKE"] == "1"
        if let s = env["PD_POINTER_EXCLUDE"], !s.isEmpty { c.pointerExclude = s }
        c.noRTC = env["PD_NO_RTC"] == "1"
        c.aynKey = env["PD_AYN_KEY"] == "1"
        c.pad = env["PD_PAD"] == "1"
        c.pairing = env["PD_PAIRING"] == "1"
        if let s = env["PD_TELEMETRY_FILE"], !s.isEmpty { c.telemetryFile = s }
        return c
    }

    public func ensureDirs() {
        let fm = FileManager.default
        for d in [dataDir, tlsDir] {
            try? fm.createDirectory(at: d, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            chmod(d.path, 0o700)      // 目录已经在时 createDirectory 不改权限
        }
    }
}

public let pocketDeckVersion = "0.1.0"
