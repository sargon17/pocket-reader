import Foundation
import ZIPFoundation

/// The one zip of a book: `text.txt`, `details.json`, `cover.jpg`, `source.<epub|pdf|md>`, `assets/<name>`.
public enum BookZip {
    /// The files of a book on disk. The text and the details are always there.
    public struct Files: Equatable, Sendable {
        public var text: URL
        public var details: URL
        public var cover: URL?
        public var source: URL?
        /// The folder of the pictures.
        public var assets: URL?

        public init(text: URL, details: URL, cover: URL? = nil, source: URL? = nil, assets: URL? = nil) {
            self.text = text
            self.details = details
            self.cover = cover
            self.source = source
            self.assets = assets
        }
    }

    /// What a zip may unpack to, so that a bad one cannot fill the phone.
    public struct Limits: Sendable {
        public var entry: UInt64
        public var total: UInt64
        public var entries: Int

        public init(entry: UInt64 = 150 << 20, total: UInt64 = 400 << 20, entries: Int = 10_000) {
            self.entry = entry
            self.total = total
            self.entries = entries
        }
    }

    public enum Failure: Error, Equatable {
        case checksum, badName(String), notAFile(String), duplicate(String), tooLarge, damaged, missing(String)
    }

    private static let sourceNames = ["source.epub", "source.pdf", "source.md"]

    /// Writes the zip and returns what the upload needs. Files are read in pieces. Text is compressed; pictures and the
    /// source file are stored as they are. A missing cover, source or picture folder is left out.
    @discardableResult
    public static func pack(_ files: Files, to zip: URL) throws -> ContentData {
        try? FileManager.default.removeItem(at: zip)
        do {
            try write(files, to: zip)
            let size = try FileManager.default.attributesOfItem(atPath: zip.path)[.size] as? NSNumber
            return ContentData(sha256: try Checksum.sha256(contentsOf: zip), bytes: size?.intValue ?? 0)
        } catch {
            try? FileManager.default.removeItem(at: zip)
            throw error
        }
    }

    private static func write(_ files: Files, to zip: URL) throws {
        let fm = FileManager.default
        let archive = try Archive(url: zip, accessMode: .create, pathEncoding: nil)
        func add(_ name: String, _ url: URL) throws {
            guard allows(name) else { throw Failure.badName(name) }
            let file = url.resolvingSymlinksInPath()
            let compressed = ["txt", "json", "md", "svg"].contains((name as NSString).pathExtension.lowercased())
            try archive.addEntry(with: name, fileURL: file, compressionMethod: compressed ? .deflate : .none)
        }
        try add("text.txt", files.text)
        try add("details.json", files.details)
        if let cover = files.cover, fm.fileExists(atPath: cover.path) { try add("cover.jpg", cover) }
        if let source = files.source, fm.fileExists(atPath: source.path) { try add("source.\(source.pathExtension.lowercased())", source) }
        if let folder = files.assets, fm.fileExists(atPath: folder.path) {
            for name in try fm.contentsOfDirectory(atPath: folder.path).sorted() where !name.hasPrefix(".") {
                try add("assets/\(name)", folder.appendingPathComponent(name))
            }
        }
    }

    static func allows(_ name: String) -> Bool {
        if name == "text.txt" || name == "details.json" || name == "cover.jpg" || sourceNames.contains(name) { return true }
        guard name.hasPrefix("assets/") else { return false }
        let file = name.dropFirst("assets/".count)
        return !file.isEmpty && !file.hasPrefix(".") && file.utf8.count <= 255
            && !file.unicodeScalars.contains { $0 == "/" || $0 == "\\" || $0.value < 32 || $0.value == 127 }
    }

    /// Checks the zip against `sha256` and unpacks it into `folder`, which must not be there yet. All or nothing: on a
    /// throw the folder is gone. The files keep the names of the zip; move them to where the library keeps them.
    public static func unpack(_ zip: URL, sha256: String, into folder: URL, limits: Limits = Limits()) throws -> Files {
        guard try Checksum.sha256(contentsOf: zip) == sha256.lowercased() else { throw Failure.checksum }
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        do {
            return try extract(zip, into: folder, limits: limits)
        } catch {
            try? fm.removeItem(at: folder)
            throw error
        }
    }

    private static func extract(_ zip: URL, into folder: URL, limits: Limits) throws -> Files {
        let fm = FileManager.default
        let archive: Archive
        do { archive = try Archive(url: zip, accessMode: .read, pathEncoding: nil) } catch { throw Failure.damaged }
        var seen = Set<String>()
        var total: UInt64 = 0
        for entry in archive {
            let name = entry.path
            guard allows(name) else { throw Failure.badName(name) }
            guard entry.type == .file else { throw Failure.notAFile(name) }
            // A disk that ignores case would write two of these into one file.
            guard seen.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw Failure.duplicate(name) }
            let declared = entry.uncompressedSize
            guard seen.count <= limits.entries, declared <= limits.entry, declared <= limits.total - total else { throw Failure.tooLarge }
            total += declared

            let target = folder.appendingPathComponent(name)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard fm.createFile(atPath: target.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            let file = try FileHandle(forWritingTo: target)
            defer { try? file.close() }
            var written: UInt64 = 0
            let checksum = try archive.extract(entry) { piece in
                written += UInt64(piece.count)
                // The sizes a zip states cannot be trusted.
                guard written <= declared else { throw Failure.tooLarge }
                try file.write(contentsOf: piece)
            }
            guard written == declared, checksum == entry.checksum else { throw Failure.damaged }
        }
        func found(_ name: String) -> URL? { seen.contains(name) ? folder.appendingPathComponent(name) : nil }
        guard let text = found("text.txt") else { throw Failure.missing("text.txt") }
        guard let details = found("details.json") else { throw Failure.missing("details.json") }
        let assets = seen.contains { $0.hasPrefix("assets/") } ? folder.appendingPathComponent("assets", isDirectory: true) : nil
        return Files(text: text, details: details, cover: found("cover.jpg"), source: sourceNames.lazy.compactMap(found).first, assets: assets)
    }
}
