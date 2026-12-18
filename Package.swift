// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Freefall",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "FreefallCore"),
        .executableTarget(name: "Freefall", dependencies: ["FreefallCore"]),
        .testTarget(name: "FreefallCoreTests", dependencies: ["FreefallCore"]),
    ]
)
