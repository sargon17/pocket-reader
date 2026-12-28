import Foundation
import ReaderCore

/// Where a book's files are in the library folder: `{id}.txt` the text, `.json` its details, `.jpg` the cover, `.assets/` the pictures
/// and `.source.<ext>` the file it was made from, kept so a later parser can read it again.
struct BookFiles: Sendable {
    let folder: URL

    /// The kinds of file kept as `{id}.source.<ext>`.
    private static let sourceTypes = ["epub", "pdf", "md"]

    func file(_ id: UUID, _ type: String = "txt") -> URL { folder.appendingPathComponent("\(id).\(type)") }

    /// When the text was last replaced; a new reading of the book is a new file.
    func written(_ id: UUID) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: file(id).path)[.modificationDate] as? Date) ?? .distantPast
    }

    /// The folder of a book's pictures. The names in `Figure.asset` are files in it.
    func assets(_ id: UUID) -> URL { file(id, "assets") }

    /// The PDF that a picture in a book's `assets` folder is cut from.
    static func pdf(ofPicture url: URL) -> URL { url.deletingLastPathComponent().deletingPathExtension().appendingPathExtension("source.pdf") }

    /// The file a book was made from, when it was kept.
    func source(_ id: UUID) -> URL? {
        Self.sourceTypes.map { file(id, "source.\($0)") }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The saved details of a book; nil when there are none, or when they cannot be read (that is logged).
    func details(_ id: UUID) -> Details? {
        guard let data = try? Data(contentsOf: file(id, "json")) else { return nil }
        do { return try JSONDecoder().decode(Details.self, from: data) } catch {
            Log.info("details of \(id) not readable: \(error)")
            return nil
        }
    }

    /// The text and details of a book, with the sidecar cut down to what lines up with the text. A figure whose picture
    /// is gone is dropped, except in a web article, which keeps it (the page shows a gap and offers to download again);
    /// `missingImages` then counts the gaps.
    func load(_ id: UUID) throws -> (Book, Details) {
        let book = Book(try String(contentsOf: file(id), encoding: .utf8))
        var saved = details(id) ?? Details()
        if var structure = saved.structure?.validated(for: book) {
            let canCut = FileManager.default.fileExists(atPath: file(id, "source.pdf").path)
            let exists = { (figure: Figure) in
                FileManager.default.fileExists(atPath: assets(id).appendingPathComponent(figure.asset).path) || (canCut && figure.region != nil)
            }
            if saved.source != nil {
                let gone = structure.figures.filter { !exists($0) }.count
                if gone > 0 { saved.missingImages = (saved.missingImages ?? 0) + gone }
            } else {
                structure.figures.removeAll { !exists($0) }
            }
            saved.structure = structure
        }
        return (book, saved)
    }

    /// Remembers that the parser of this version could not read the kept file again, so the next open does not try again.
    func markTried(_ id: UUID, version: Int) {
        guard var saved = details(id) else { return }
        saved.triedVersion = version
        do { try JSONEncoder().encode(saved).write(to: file(id, "json"), options: .atomic) } catch { Log.info("details of \(id) not saved: \(error)") }
    }

    // MARK: A new book

    /// Writes the pictures and the source file of an import. The pictures are added to the folder; the caller removes the unused ones.
    func keepStructure(_ imported: ImportedText, for id: UUID, written: inout [URL]) throws {
        let fm = FileManager.default
        if !imported.assets.isEmpty { try fm.createDirectory(at: assets(id), withIntermediateDirectories: true) }
        for (name, data) in imported.assets {
            let destination = try Self.destination(of: name, in: assets(id))
            if !fm.fileExists(atPath: destination.path) { written.append(destination) }
            try data.write(to: destination, options: .atomic)
        }
        if let kept = imported.source {
            // The new copy is in place before another type is removed.
            try kept.data.write(to: file(id, "source.\(kept.ext)"), options: .atomic)
            for type in Self.sourceTypes where type != kept.ext { try? fm.removeItem(at: file(id, "source.\(type)")) }
        }
    }

    /// Every file of a book: text, details, cover, pictures, source file, and what a stopped upgrade left.
    func removeAll(_ id: UUID) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix("\(id).") { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
    }

    private static func destination(of name: String, in folder: URL) throws -> URL {
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/") else { throw CocoaError(.fileWriteInvalidFileName) }
        return folder.appendingPathComponent(name)
    }

    // MARK: A new reading of a book

    /// A new reading of a book written beside its own files, to take their place in one step (`replace`).
    struct Staging: Sendable {
        /// Each target is replaced by the staged file; with no staged file the target is removed.
        fileprivate var moves: [(staged: URL?, target: URL)] = []
    }

    /// Writes the text, details, pictures, cover and source file of `imported` next to the book's own, under temporary names.
    func stage(_ imported: ImportedText, for id: UUID) throws -> Staging {
        let fm = FileManager.default
        var staging = Staging()
        func put(_ target: URL, _ write: (URL) throws -> Void) throws {
            let staged = target.appendingPathExtension("new")
            try? fm.removeItem(at: staged)
            staging.moves.append((staged, target))
            try write(staged)
        }
        do {
            try put(file(id)) { try imported.body.write(to: $0, atomically: true, encoding: .utf8) }
            try put(file(id, "json")) { try JSONEncoder().encode(imported.details).write(to: $0, options: .atomic) }
            if let data = imported.cover, let jpeg = Cover.jpeg(data, side: 1200) {
                try put(cover(id)) { try jpeg.write(to: $0, options: .atomic) }
            }
            if imported.assets.isEmpty {
                if fm.fileExists(atPath: assets(id).path) { staging.moves.append((nil, assets(id))) }
            } else {
                try put(assets(id)) { folder in
                    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                    for (name, data) in imported.assets { try data.write(to: try Self.destination(of: name, in: folder), options: .atomic) }
                }
            }
            if let kept = imported.source {
                try put(file(id, "source.\(kept.ext)")) { try kept.data.write(to: $0, options: .atomic) }
                for type in Self.sourceTypes where type != kept.ext && fm.fileExists(atPath: file(id, "source.\(type)").path) {
                    staging.moves.append((nil, file(id, "source.\(type)")))
                }
            }
        } catch {
            discard(staging)
            throw error
        }
        return staging
    }

    private func cover(_ id: UUID) -> URL { file(id, "jpg") }

    func text(in staging: Staging, of id: UUID) -> String? {
        staging.moves.first { $0.target == file(id) }?.staged.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    func discard(_ staging: Staging) {
        for move in staging.moves { if let staged = move.staged { try? FileManager.default.removeItem(at: staged) } }
    }

    /// Puts the staged files in the place of the book's own, then runs `then` (saving the list). If a step fails, every file is put back
    /// as it was and the error is thrown: a book is wholly the old reading or wholly the new one.
    func replace(_ staging: Staging, then: () throws -> Void) throws {
        let fm = FileManager.default
        var done: [(target: URL, backup: URL?)] = []
        do {
            for move in staging.moves {
                var backup: URL?
                if fm.fileExists(atPath: move.target.path) {
                    let aside = move.target.appendingPathExtension("old")
                    try? fm.removeItem(at: aside)
                    try fm.moveItem(at: move.target, to: aside)
                    backup = aside
                }
                done.append((move.target, backup))
                if let staged = move.staged { try fm.moveItem(at: staged, to: move.target) }
            }
            try then()
        } catch {
            for step in done.reversed() {
                try? fm.removeItem(at: step.target)
                if let backup = step.backup { try? fm.moveItem(at: backup, to: step.target) }
            }
            discard(staging)
            throw error
        }
        for step in done { if let backup = step.backup { try? fm.removeItem(at: backup) } }
    }
}
