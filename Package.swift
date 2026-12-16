// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CSVPeek",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "PeekCore"),
        .executableTarget(name: "CSVPeek", dependencies: ["PeekCore"]),
        .testTarget(name: "CSVPeekTests", dependencies: ["CSVPeek"]),
        .testTarget(name: "PeekCoreTests", dependencies: ["PeekCore"])
    ]
)
