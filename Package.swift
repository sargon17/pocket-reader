// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "PocketReader",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "PocketReader",
            path: "Sources/PocketReader",
            linkerSettings: [.linkedFramework("Carbon")]
        ),
        .testTarget(name: "PocketReaderTests", dependencies: ["PocketReader"], path: "Tests/PocketReaderTests"),
    ]
)
