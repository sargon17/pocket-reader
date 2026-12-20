// swift-tools-version:5.10
import Foundation
import PackageDescription

// The library and reader window draw with Rune (ui/, Rust). scripts/build-ui.sh builds it into
// build/ui; without it the app links a stub (ui/c/stub.c) and draws the page with AppKit, so
// `swift build` and `swift test` need no Rust.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let uiLibrary = "\(root)/build/ui"
let rustUI = FileManager.default.fileExists(atPath: "\(uiLibrary)/libpocket_reader_ui.a")
// What the Rust library links against (`cargo rustc -- --print native-static-libs`).
let uiFrameworks = ["AppKit", "ApplicationServices", "Carbon", "CoreFoundation", "CoreGraphics", "CoreServices", "CoreText",
                    "CoreVideo", "Foundation", "ImageIO", "IOKit", "Metal", "Network", "QuartzCore", "Security", "UniformTypeIdentifiers"]

let package = Package(
    name: "PocketReader",
    platforms: [.macOS(.v14)],
    // ReaderCore (text, EPUB, PDF, Markdown, chapters, pages, word times) is shared with the iPhone app.
    dependencies: [.package(path: "ReaderCore")],
    targets: [
        .target(
            name: "PocketReaderUI",
            path: "ui/c",
            cSettings: rustUI ? [.define("PR_UI_LINKED")] : [],
            linkerSettings: rustUI
                ? [.unsafeFlags(["-L", uiLibrary]), .linkedLibrary("pocket_reader_ui"), .linkedLibrary("iconv"), .linkedLibrary("objc")]
                    + uiFrameworks.map { .linkedFramework($0) }
                : []
        ),
        .executableTarget(
            name: "PocketReader",
            dependencies: [.product(name: "ReaderCore", package: "ReaderCore"), "PocketReaderUI"],
            path: "Sources/PocketReader",
            linkerSettings: [.linkedFramework("Carbon")]
        ),
        .testTarget(name: "PocketReaderTests", dependencies: ["PocketReader"], path: "Tests/PocketReaderTests"),
    ]
)
