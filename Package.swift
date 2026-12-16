// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "stagehand",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Stagehand", targets: ["Stagehand"])],
    targets: [
        .target(name: "StagehandCore"),
        .target(name: "StagehandPlatform", dependencies: ["StagehandCore"]),
        .executableTarget(
            name: "Stagehand",
            dependencies: ["StagehandCore", "StagehandPlatform"],
            resources: [.copy("Resources/Phosphor")]
        ),
        .target(name: "StagehandTestSupport", dependencies: ["StagehandCore"], path: "Tests/StagehandTestSupport"),
        .testTarget(name: "StagehandCoreTests", dependencies: ["StagehandCore", "StagehandTestSupport"]),
        .testTarget(
            name: "StagehandPlatformTests",
            dependencies: ["StagehandPlatform", "StagehandCore", "StagehandTestSupport"]
        ),
        .testTarget(name: "StagehandTests", dependencies: ["Stagehand", "StagehandTestSupport"])
    ]
)
