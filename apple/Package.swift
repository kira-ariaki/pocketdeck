// swift-tools-version:6.0
import PackageDescription

// DeckCore：纯逻辑（Foundation / Network / Security / CryptoKit / Observation），Mac 上 swift test 直接跑。
// DeckUI：SwiftUI 界面，iPhone 壳与 Thor 壳共用。
let package = Package(
    name: "PocketDeckApple",
    platforms: [.iOS("27.1"), .macOS("26.0")],
    products: [
        .library(name: "DeckCore", targets: ["DeckCore"]),
        .library(name: "DeckUI", targets: ["DeckUI"]),
    ],
    targets: [
        .target(name: "DeckCore", path: "Sources/DeckCore",
                resources: [.copy("Resources/keycodes.json"), .copy("Resources/demo-touchbar.png"), .copy("Resources/locales")]),
        .target(name: "DeckUI", dependencies: ["DeckCore"], path: "Sources/DeckUI"),
        .testTarget(name: "DeckUITests", dependencies: ["DeckUI"]),
        .testTarget(name: "DeckCoreTests", dependencies: ["DeckCore"], path: "Tests/DeckCoreTests"),
    ],
    swiftLanguageModes: [.v5]
)
