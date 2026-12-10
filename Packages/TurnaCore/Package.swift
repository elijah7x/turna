// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TurnaCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "TurnaCore", targets: ["TurnaCore"]),
    ],
    targets: [
        .target(name: "TurnaCore"),
        .testTarget(name: "TurnaCoreTests", dependencies: ["TurnaCore"]),
    ]
)
