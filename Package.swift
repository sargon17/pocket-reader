// swift-tools-version:5.10
import Foundation
import PackageDescription

// The library and reader window is drawn by ui/ (Blood). scripts/build-ui.sh builds it into
// build/ui; without it the app links a stub (ui/c/stub.c) whose window can't open, so
// `swift build` and `swift test` need no Blood.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let uiLibrary = "\(root)/build/ui"
let drawnUI = FileManager.default.fileExists(atPath: "\(uiLibrary)/libpocket_reader_ui.dylib")

let package = Package(
    name: "PocketReader",
    platforms: [.macOS("26.0")],
    // ReaderCore (text, EPUB, PDF, Markdown, chapters, pages, word times) is shared with the iPhone app.
    dependencies: [.package(path: "ReaderCore")],
    targets: [
        .target(
            name: "PocketReaderUI",
            path: "ui/c",
            cSettings: drawnUI ? [.define("PR_UI_LINKED")] : [],
            // The app finds the library in its bundle, a debug build (`swift run`, `swift test`) in build/ui.
            linkerSettings: drawnUI
                ? [.unsafeFlags(["-L", uiLibrary, "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
                   .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", uiLibrary], .when(configuration: .debug)),
                   .linkedLibrary("pocket_reader_ui")]
                : []
        ),
        .target(name: "PDFSelectionFonts"),
        .executableTarget(
            name: "PocketReader",
            dependencies: [.product(name: "ReaderCore", package: "ReaderCore"), "PocketReaderUI", "PDFSelectionFonts"],
            path: "Sources/PocketReader",
            linkerSettings: [.linkedFramework("Carbon")]
        ),
        .testTarget(name: "PocketReaderTests", dependencies: ["PocketReader", "PDFSelectionFonts"], path: "Tests/PocketReaderTests"),
    ]
)
