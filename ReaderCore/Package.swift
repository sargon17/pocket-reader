// swift-tools-version: 6.0
import PackageDescription

// Pure logic: text, word timing, file formats. Builds and tests on Linux too.
let package = Package(
    name: "ReaderCore",
    platforms: [.iOS("26.0"), .macOS("14.0")],
    products: [.library(name: "ReaderCore", targets: ["ReaderCore"])],
    dependencies: [.package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.19")],
    targets: [
        .target(name: "ReaderCore", dependencies: ["ZIPFoundation"]),
        .testTarget(name: "ReaderCoreTests", dependencies: ["ReaderCore", "ZIPFoundation"])
    ]
)
