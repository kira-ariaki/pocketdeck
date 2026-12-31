import XCTest
@testable import PocketDeckCore

final class PanelValidationTests: XCTestCase {
    static var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    lazy var keymap: Keymap = try! Keymap.load(Self.repoRoot.appendingPathComponent("protocol/keycodes.json"))

    func item(_ id: String, _ action: JSONObject) -> JSONObject { ["id": id, "label": id, "icon": NSNull(), "action": action] }
    func sc(_ keys: [String]) -> JSONObject { ["type": "shortcut", "keys": keys] }

    func base() -> JSONObject {
        ["id": "t", "title": "T", "match": ["bundle_ids": ["com.x"]],
         "strip": [item("s1", sc(["esc"]))],
         "deck": ["cols": 2, "rows": 2, "items": [item("d1", ["type": "launch", "bundle_id": "com.apple.Terminal"]),
                                                  item("d2", ["type": "system", "op": "mute"]),
                                                  item("d3", ["type": "activate", "pid": 12])]]]
    }

    func validate(_ o: JSONObject) -> Result<Panel, Error> {
        let d = try! JSONSerialization.data(withJSONObject: o)
        return Result { try PanelValidator.validate(d, keymap: keymap) }
    }

    func assertRejected(_ o: JSONObject, _ msg: String, file: StaticString = #filePath, line: UInt = #line) {
        if case .success = validate(o) { XCTFail("should reject: \(msg)", file: file, line: line) }
    }

    func testBuiltinPanelsAreValid() throws {
        let dir = Self.repoRoot.appendingPathComponent("panels")
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
        XCTAssertEqual(files.count, 5)
        for f in files {
            XCTAssertNoThrow(try PanelValidator.validate(Data(contentsOf: f), keymap: keymap), f.lastPathComponent)
        }
    }

    func testValidBase() throws {
        let p = try validate(base()).get()
        XCTAssertEqual(p.id, "t")
        XCTAssertEqual(p.items.count, 3)
        XCTAssertNotNil(p.item("s1"))
        XCTAssertNotNil(p.item("d2"))
    }

    func testRejections() {
        var o = base(); o["id"] = nil; assertRejected(o, "missing id")
        o = base(); o["title"] = 3; assertRejected(o, "title not string")
        o = base(); o["match"] = ["bundle_ids": "com.x"]; assertRejected(o, "bundle_ids not array")
        o = base(); o["strip"] = (0..<9).map { item("s\($0)", sc(["a"])) }; assertRejected(o, "strip > 8")
        o = base(); o["deck"] = ["cols": 1, "rows": 2, "items": (0..<3).map { item("d\($0)", sc(["a"])) }]; assertRejected(o, "cols*rows < items")
        o = base(); o["deck"] = ["cols": 5, "rows": 1, "items": []]; assertRejected(o, "cols > 4")
        o = base(); o["deck"] = ["cols": 0, "rows": 1, "items": []]; assertRejected(o, "cols < 1")
        o = base(); o["deck"] = ["cols": 1.5, "rows": 1, "items": []]; assertRejected(o, "cols not integer")
        o = base(); o["strip"] = [item("r", ["type": "ref", "id": "d1"])]; assertRejected(o, "ref in panel")
        o = base(); o["strip"] = [item("k", sc(["cmd", "hyper"]))]; assertRejected(o, "unknown key")
        o = base(); o["strip"] = [item("k", sc(["cmd", "shift"]))]; assertRejected(o, "no main key")
        o = base(); o["strip"] = [item("k", sc(["a", "b"]))]; assertRejected(o, "two main keys")
        o = base(); o["strip"] = [item("k", sc([]))]; assertRejected(o, "empty keys")
        o = base(); o["strip"] = [item("k", ["type": "system", "op": "shutdown"])]; assertRejected(o, "bad op")
        o = base(); o["strip"] = [item("k", ["type": "exec", "cmd": "ls"])]; assertRejected(o, "exec")
        o = base(); o["strip"] = [item("k", ["type": "launch"])]; assertRejected(o, "launch no bundle")
        o = base(); o["strip"] = [item("d1", sc(["a"]))]; assertRejected(o, "duplicate id across strip/deck")
        o = base(); o["strip"] = [["id": "k", "label": "k", "action": sc(["a"])]]; assertRejected(o, "icon missing")
        o = base(); o["strip"] = [["id": "k", "label": "k", "icon": 3, "action": sc(["a"])]]; assertRejected(o, "icon wrong type")
        o = base(); o["strip"] = [["id": "k", "icon": NSNull(), "action": sc(["a"])]]; assertRejected(o, "label missing")
        XCTAssertThrowsError(try PanelValidator.validate(Data("{".utf8), keymap: keymap))
    }

    func testShortcutResolution() {
        XCTAssertEqual(keymap.resolveShortcut(["cmd", "shift", "p"])?.code, 35)
        XCTAssertEqual(keymap.resolveShortcut(["shift", "cmd", "p"])?.mods, ["cmd", "shift"])
        XCTAssertEqual(keymap.resolveShortcut(["`"])?.code, 50)
        XCTAssertEqual(keymap.resolveShortcut(["\\"])?.code, 42)
        XCTAssertEqual(keymap.resolveShortcut(["f12"])?.code, 111)
        XCTAssertNil(keymap.resolveShortcut(["cmd"]))
    }

    func testLibraryOverrideAndFallback() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pdpanels-\(getpid())")
        let user = tmp.appendingPathComponent("user")
        try? FileManager.default.removeItem(at: tmp)
        try FileManager.default.createDirectory(at: user, withIntermediateDirectories: true)
        var t = base(); t["id"] = "terminal"; t["title"] = "Mine"; t["match"] = ["bundle_ids": ["com.apple.Terminal"]]
        try JSONSerialization.data(withJSONObject: t).write(to: user.appendingPathComponent("t.json"))
        var bad = base(); bad["id"] = "default"; bad["deck"] = ["cols": 9, "rows": 1, "items": []]
        try JSONSerialization.data(withJSONObject: bad).write(to: user.appendingPathComponent("default.json"))
        let lib = PanelLibrary.load(builtinDir: Self.repoRoot.appendingPathComponent("panels"), userDir: user, keymap: keymap)
        XCTAssertEqual(lib.select(bundleId: "com.apple.Terminal")?.title, "Mine")
        XCTAssertEqual(lib.select(bundleId: "com.googlecode.iterm2")?.id, "default", "用户 terminal 覆盖后，内置 terminal 的其他 bundle 不再匹配")
        XCTAssertEqual(lib.select(bundleId: "com.google.Chrome")?.id, "browser")
        XCTAssertEqual(lib.select(bundleId: "nope")?.id, "default")
        XCTAssertTrue(lib.select(bundleId: "nope")!.builtin, "坏的用户 default → 内置 default")
        XCTAssertEqual(lib.rejected.count, 1)
    }
}
