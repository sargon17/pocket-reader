// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "PocketReader",
    platforms: [.macOS(.v14)],
    // ReaderCore (text, EPUB, PDF, Markdown, chapters, pages, word times) is shared with the iPhone app.
    dependencies: [.package(path: "ReaderCore")],
    targets: [
        .executableTarget(
            name: "PocketReader",
            dependencies: [.product(name: "ReaderCore", package: "ReaderCore")],
            path: "Sources/PocketReader",
            linkerSettings: [.linkedFramework("Carbon")]
        ),
        .testTarget(name: "PocketReaderTests", dependencies: ["PocketReader"], path: "Tests/PocketReaderTests"),
    ]
)
