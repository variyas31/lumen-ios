// swift-tools-version: 6.0
// LumenKit: platform-independent core of the app. Builds and tests on macOS and Linux,
// so the logic that matters most (parsing, dedupe, clustering, ranking, fact checking,
// AI routing, posture) is verified without a simulator.
import PackageDescription

let package = Package(
    name: "LumenKit",
    platforms: [.iOS("26.0"), .macOS("26.0")],   // string form: works with every 6.x toolchain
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
        // Developer tool: runs story grouping on live feeds (CI job "Story grouping lab"). Not in the app.
        .executableTarget(
            name: "ClusterLab",
            dependencies: ["LumenCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "LumenCoreTests",
            dependencies: ["LumenCore", "LumenDesign"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
