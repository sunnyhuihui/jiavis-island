// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "jiavis-island",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "jiavis-island", targets: ["JiavisIsland"]),
        .executable(name: "jiavis", targets: ["IslandBridge"])
    ],
    targets: [
        .target(name: "IslandCore"),
        .executableTarget(name: "JiavisIsland", dependencies: ["IslandCore"]),
        .executableTarget(name: "IslandBridge", dependencies: ["IslandCore"]),
        // A plain executable also works with Apple's standalone Command Line Tools.
        .executableTarget(name: "IslandChecks", dependencies: ["IslandCore"], path: "Tests/IslandCoreTests")
    ]
)
