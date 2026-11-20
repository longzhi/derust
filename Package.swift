// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Derust",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "DerustCore"),
        .executableTarget(name: "Derust", dependencies: ["DerustCore"]),
        .testTarget(name: "DerustCoreTests", dependencies: ["DerustCore"]),
    ],
    swiftLanguageModes: [.v5]
)
