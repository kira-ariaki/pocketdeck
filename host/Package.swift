// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "PocketDeck",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "PocketDeck", targets: ["PocketDeck"]),
    ],
    targets: [
        // Thor 内核遥测的结构体定义（ThorTelemetry.h 原样，见 NOTICE）
        .target(name: "CThorTelemetry", path: "Sources/CThorTelemetry"),
        .target(name: "PocketDeckCore", dependencies: ["CThorTelemetry"], path: "Sources/PocketDeckCore"),
        .executableTarget(name: "PocketDeck", dependencies: ["PocketDeckCore"], path: "Sources/PocketDeck"),
        .testTarget(name: "PocketDeckCoreTests", dependencies: ["PocketDeckCore", "CThorTelemetry"], path: "Tests/PocketDeckCoreTests"),
    ],
    swiftLanguageVersions: [.v5]
)
