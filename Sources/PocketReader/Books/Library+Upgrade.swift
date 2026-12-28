import Foundation
import ReaderCore

/// A new reading of a book, written beside its files: the place in the new text and the new length.
struct BookUpgrade: Sendable {
    var staging: BookFiles.Staging
    var length: Int
    /// The place in the old text this was made for, and where it is in the new one.
    var from: Int
    var position: Int
}

/// Reading a book's file again with a newer parser. The work (reading the file, comparing texts, writing files) runs off the main actor;
/// only the last step, `Library.upgrade`, runs on it.
extension Library {
    /// The book that a new import of the same file replaces: same title and author, a similar length, and made by an
    /// older parser (or from before the file was kept). A book a current parser made is another edition, not an older copy.
    nonisolated static func candidate(for imported: ImportedText, among items: [LibraryItem], files: BookFiles) -> LibraryItem? {
        func key(_ s: String?) -> String { (s ?? "").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let newest = imported.details.version else { return nil }
        let length = imported.body.utf16.count
        return items.filter { item in
            guard key(item.title) == key(imported.title), key(item.author) == key(imported.author),
                  item.length > 0, (0.5...2.0).contains(Double(length) / Double(item.length)) else { return false }
            let saved = files.details(item.id)
            guard files.source(item.id) == nil || (saved?.version ?? 0) < newest,
                  !Upgrade.losesPictures(old: saved?.structure, new: imported.details.structure, fileType: imported.source?.ext ?? "") else { return false }
            // Titles repeat ("Microsoft Word - doc"): only a text that is in the new one is an older copy of it.
            return (try? String(contentsOf: files.file(item.id), encoding: .utf8)).map { Alignment.overlap($0, imported.body) >= 0.6 } ?? false
        }
        .min { abs($0.length - length) < abs($1.length - length) }
    }

    /// Writes a new reading of `old` beside its files, and works out where its place goes. The book itself is not touched.
    nonisolated static func stage(_ imported: ImportedText, replacing old: LibraryItem, files: BookFiles) throws -> BookUpgrade {
        let oldText = (try? String(contentsOf: files.file(old.id), encoding: .utf8)) ?? ""
        return BookUpgrade(staging: try files.stage(imported, for: old.id), length: imported.body.utf16.count,
                           from: old.position, position: Upgrade.position(old.position, from: oldText, to: imported.body))
    }

    /// The older copy of a new import, with the new reading ready to replace it.
    func olderCopy(of imported: ImportedText) async throws -> (LibraryItem, BookUpgrade)? {
        let items = items, files = files
        return try await Task.detached {
            guard let old = Self.candidate(for: imported, among: items, files: files) else { return nil }
            return (old, try Self.stage(imported, replacing: old, files: files))
        }.value
    }

    /// On open: a book that has its source and was made by an older parser is read again. A file that cannot be read again is not
    /// tried again with this parser version; the book stays as it is.
    func refreshIfStale(_ item: LibraryItem) async {
        let files = files
        guard let source = files.source(item.id), let newest = Importer.version(forExtension: source.pathExtension) else { return }
        let item = self.item(item.id) ?? item
        do {
            let upgrade: BookUpgrade? = try await Task.detached {
                let saved = files.details(item.id) ?? Details()
                guard (saved.version ?? 0) < newest, saved.triedVersion != newest else { return nil }
                var imported = try await Importer.read(source)
                if Upgrade.losesPictures(old: saved.structure, new: imported.details.structure, fileType: source.pathExtension) {
                    throw UpgradeError.picturesNotReachable
                }
                // The kept file is the one just read: it stays as it is.
                imported.source = nil
                return try Self.stage(imported, replacing: item, files: files)
            }.value
            if let upgrade { try self.upgrade(item, with: upgrade) }
        } catch {
            Log.info("book not read again: \(error)")
            files.markTried(item.id, version: newest)
        }
    }
}

private enum UpgradeError: Error {
    case picturesNotReachable
}
