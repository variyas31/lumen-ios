// swift-tools-version: 6.0
// LumenKit: platform-independent core of the app. Builds and tests on macOS and Linux,
// so the logic that matters most (parsing, dedupe, clustering, ranking, fact checking,
// AI routing, posture) is verified without a simulator.
import PackageDescription

let package = Package(
    name: "LumenKit",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "LumenCore", targets: ["LumenCore"]),
        .library(name: "LumenDesign", targets: ["LumenDesign"]),
    ],
    targets: [
        .target(
            name: "LumenCore",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .target(
            name: "LumenDesign",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "LumenCoreTests",
            dependencies: ["LumenCore", "LumenDesign"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
