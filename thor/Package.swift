// swift-tools-version:6.0
import PackageDescription

// Thor 下屏壳：无边框、不抢焦点的面板，里面是 DeckUI 的 ThorRoot。组装 app 用 build.sh。
let package = Package(
    name: "PocketDeckThor",
    platforms: [.macOS("26.0")],
    dependencies: [.package(path: "../apple")],
    targets: [
        .target(name: "ThorShell", dependencies: [.product(name: "DeckCore", package: "apple"), .product(name: "DeckUI", package: "apple")]),
        .executableTarget(name: "PocketDeckThor", dependencies: ["ThorShell"]),
        .testTarget(name: "ThorShellTests", dependencies: ["ThorShell"]),
    ],
    swiftLanguageModes: [.v5]
)
