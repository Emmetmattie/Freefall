// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Midair",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "MidairCore"),
        .executableTarget(name: "Midair", dependencies: ["MidairCore"]),
        .testTarget(name: "MidairCoreTests", dependencies: ["MidairCore"]),
    ]
)
