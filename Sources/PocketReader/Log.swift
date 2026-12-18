import Foundation
import os

/// Writes to the unified log and to ~/Library/Logs/PocketReader/app.log,
/// so a reading can be checked after the fact with `tail`.
/// POCKET_READER_LOG_DIR moves the file; under XCTest it goes to a temporary folder, never the real log.
enum Log {
    private static let logger = Logger(subsystem: "dev.pocketreader", category: "app")
    private static let queue = DispatchQueue(label: "dev.pocketreader.log")
    static let directory: URL = {
        let dir: URL
        if let override = ProcessInfo.processInfo.environment["POCKET_READER_LOG_DIR"], !override.isEmpty {
            dir = URL(fileURLWithPath: override, isDirectory: true)
        } else if NSClassFromString("XCTestCase") != nil {
            dir = FileManager.default.temporaryDirectory.appendingPathComponent("PocketReaderTests-log", isDirectory: true)
        } else {
            dir = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Logs/PocketReader", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    private static let handle: FileHandle? = {
        let url = directory.appendingPathComponent("app.log")
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let h = try? FileHandle(forWritingTo: url)
        _ = try? h?.seekToEnd()
        return h
    }()
    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func info(_ message: String) {
        logger.info("\(message, privacy: .public)")
        queue.async {
            let line = "\(formatter.string(from: Date())) \(message)\n"
            handle?.write(Data(line.utf8))
        }
    }
}
