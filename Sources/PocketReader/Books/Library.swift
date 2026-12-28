import Foundation
import ImageIO
import Observation
import ReaderCore

/// One text in the library. The text itself is in a file beside the list.
struct LibraryItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var author: String?
    /// Both in UTF-16 units, see `Book`.
    var length: Int
    var position = 0
    var opened = Date()
    var reading: Reading?
    var articleURLs: [URL]?

    var progress: Double { length > 0 ? min(Double(position) / Double(length), 1) : 0 }
}

/// How much of a text was read, for the pages a day and an hour. Jumps do not count.
struct Reading: Codable, Hashable {
    var units = 0
    var seconds = 0.0
    var day = Date.distantPast
    var unitsToday = 0

    mutating func add(units: Int, seconds: Double) {
        if !Calendar.current.isDateInToday(day) { day = Date(); unitsToday = 0 }
        self.units += units
        self.seconds += seconds
        unitsToday += units
    }
    var today: Int { Calendar.current.isDateInToday(day) ? unitsToday : 0 }
    /// Characters an hour; nothing in the first minute, when it would jump around.
    var pace: Double? { seconds >= 60 ? Double(units) / seconds * 3600 : nil }
}

/// The texts and where the reader stopped in each one, in Application Support/PocketReader/Library.
/// The same format as the iPhone app.
@Observable @MainActor
final class Library {
    static let shared = Library()

    private(set) var items: [LibraryItem] = []
    /// Reading by day, kept after a text is deleted.
    private(set) var readingLog = ReadingLog() { didSet { addOthers() } }
    /// `readingLog` with what the other devices read (sync): what the stats show. Never saved.
    private(set) var shownLog = ReadingLog()
    /// What the other devices read, by day and by book. Sync sets it.
    var others = ReadingLog() { didSet { addOthers() } }
    var otherReading: [UUID: Spent] = [:]
    /// Titles of the books that are only on other devices, by their id in `others`.
    var otherTitles: [String: String] = [:]
    /// library.json or days.json is there and could not be read: sync must not run.
    private(set) var unreadable = false
    /// Called after library.json was saved.
    @ObservationIgnored var onChange: (() -> Void)?
    /// The reader on screen, so that sync does not pull the book from under it.
    @ObservationIgnored weak var openReader: Reader?
    let folder: URL
    /// The files of the books in `folder`.
    let files: BookFiles
    private var retryingImages = Set<UUID>()
    private var list: URL { folder.appendingPathComponent("library.json") }
    private var days: URL { folder.appendingPathComponent("days.json") }

    init(folder: URL = Settings.supportDirectory.appendingPathComponent("Library", isDirectory: true)) {
        self.folder = folder
        files = BookFiles(folder: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: list.path) {
            do { items = try JSONDecoder().decode([LibraryItem].self, from: Data(contentsOf: list)) } catch {
                unreadable = true
                Log.info("library.json not readable: \(error)")
            }
        }
        if FileManager.default.fileExists(atPath: days.path) {
            do {
                readingLog = try JSONDecoder().decode(ReadingLog.self, from: Data(contentsOf: days))
            } catch {
                // Keep the damaged file to look at, and start again; the old totals are not counted a second time.
                Log.info("days not read: \(error)")
                unreadable = true
                let damaged = folder.appendingPathComponent("days.damaged.json")
                try? FileManager.default.removeItem(at: damaged)
                try? FileManager.default.moveItem(at: days, to: damaged)
                saveLog() // or the next launch takes this for the first run with days, and counts the totals again
            }
        } else {
            // The first run with days: what the texts already hold counts in the totals, but on no day.
            let old = items.compactMap(\.reading).reduce(Spent()) { $0 + Spent(units: $1.units, seconds: $1.seconds) }
            readingLog = ReadingLog(before: old)
            saveLog()
        }
        addOthers() // `didSet` does not run in an initializer
    }

    private func addOthers() {
        var sum = readingLog
        sum.add(others)
        shownLog = sum
    }

    private func file(_ id: UUID, _ type: String = "txt") -> URL { folder.appendingPathComponent("\(id).\(type)") }
    func cover(_ id: UUID) -> URL { file(id, "jpg") }

    private func assets(_ id: UUID) -> URL { file(id, "assets") }
    func asset(_ id: UUID, _ name: String) -> URL { assets(id).appendingPathComponent(name) }

    func articleThumbnail(_ id: UUID) async -> URL? {
        let metadata = file(id, "json"), folder = assets(id)
        return await Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: metadata),
                  let details = try? JSONDecoder().decode(Details.self, from: data) else { return nil }
            for figure in details.structure?.figures ?? [] {
                let url = folder.appendingPathComponent(figure.asset)
                if FileManager.default.fileExists(atPath: url.path) { return url }
            }
            return nil
        }.value
    }

    func article(_ url: URL) -> LibraryItem? {
        items.first { $0.articleURLs?.contains(url) == true }
    }

    /// Keep the original text so offsets and reading progress still describe the saved article.
    func add(_ imported: ImportedText, requestedURL: URL? = nil) async throws -> LibraryItem {
        let source = imported.details.source.flatMap { ArticleInbox.articleURL($0.absoluteString) }
        let articleURLs = [requestedURL, source == requestedURL ? nil : source].compactMap { $0 }
        if let old = articleURLs.compactMap(article).first, let index = items.firstIndex(where: { $0.id == old.id }) {
            var next = items
            let existing = old.articleURLs ?? []
            next[index].articleURLs = existing + articleURLs.filter { !existing.contains($0) }
            if next[index] != old { try persist(next) }
            return items[index]
        }
        if articleURLs.isEmpty, let old = items.first(where: {
            $0.articleURLs == nil && $0.length == imported.body.utf16.count
                && (try? String(contentsOf: file($0.id), encoding: .utf8)) == imported.body
        }) {
            try keep(imported, for: old.id)
            opened(old.id)
            return items[0]
        }
        if articleURLs.isEmpty, let (old, prepared) = try await olderCopy(of: imported) { return try upgrade(old, with: prepared) }
        let item = LibraryItem(title: imported.title, author: imported.author, length: imported.body.utf16.count,
                               articleURLs: articleURLs.isEmpty ? nil : articleURLs)
        do {
            try imported.body.write(to: file(item.id), atomically: true, encoding: .utf8)
            try keep(imported, for: item.id)
            try persist([item] + items)
        } catch {
            removeFiles(item.id)
            throw error
        }
        return item
    }

    /// Writes the cover, pictures, source file and details of an import. `imported.assets` are written into the book's
    /// `{id}.assets` folder (what is there stays); afterwards every picture no figure uses is removed.
    private func keep(_ imported: ImportedText, for id: UUID) throws {
        // A read of a Markdown file that cannot reach its pictures must not take away those the book has.
        if Upgrade.losesPictures(old: files.details(id)?.structure, new: imported.details.structure, fileType: imported.source?.ext ?? "") { return }
        if let data = imported.cover, let cover = Cover.jpeg(data, side: 1200) {
            try cover.write(to: self.cover(id), options: .atomic)
            Cover.forget()
        }
        var written: [URL] = []
        do {
            try files.keepStructure(imported, for: id, written: &written)
            try JSONEncoder().encode(imported.details).write(to: file(id, "json"), options: .atomic)
        } catch {
            for destination in written { try? FileManager.default.removeItem(at: destination) }
            throw error
        }
        let needed = Set(imported.details.structure?.figures.map(\.asset) ?? [])
        if let files = try? FileManager.default.contentsOfDirectory(at: assets(id), includingPropertiesForKeys: nil) {
            for file in files where !needed.contains(file.lastPathComponent) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    func retryImages(_ id: UUID) async throws -> Details {
        guard let item = item(id), let source = item.articleURLs?.first,
              retryingImages.insert(id).inserted else { throw ArticleMediaError.unavailable }
        defer { retryingImages.remove(id) }

        let imported = try await ArticleImporter.read(source)
        guard self.item(id) != nil else { throw ArticleMediaError.unavailable }
        let oldBody = try String(contentsOf: file(id), encoding: .utf8)
        guard oldBody == imported.body else { throw ArticleMediaError.changed }
        var details = try JSONDecoder().decode(Details.self, from: Data(contentsOf: file(id, "json")))
        guard let old = details.structure, let fresh = imported.details.structure else { return details }

        let folder = assets(id)
        let unreadable = await Task.detached {
            Set(old.figures.compactMap { figure in
                Self.isReadableImage(folder.appendingPathComponent(figure.asset)) ? nil : figure.asset
            })
        }.value
        guard self.item(id) != nil else { throw ArticleMediaError.unavailable }

        var figures = old.figures
        var recovered = [String: Data]()
        var added = 0
        for candidate in fresh.figures {
            guard let data = imported.assets[candidate.asset] else { continue }
            if let index = figures.firstIndex(where: { Self.sameFigure($0, candidate) }) {
                guard unreadable.contains(figures[index].asset) else { continue }
                figures[index] = candidate
            } else {
                figures.append(candidate)
                added += 1
            }
            recovered[candidate.asset] = data
        }
        let stillUnreadable = figures.filter { unreadable.contains($0.asset) }.count
        let missing = max(0, (details.missingImages ?? 0) - added)
        details.missingImages = missing
        if !recovered.isEmpty {
            let ordered = figures.enumerated().sorted { lhs, rhs in
                if lhs.element.at != rhs.element.at { return lhs.element.at < rhs.element.at }
                let left = lhs.element.sourceIndex ?? lhs.offset
                let right = rhs.element.sourceIndex ?? rhs.offset
                return left == right ? lhs.offset < rhs.offset : left < right
            }.map(\.element)
            var structure = old
            structure.figures = ordered
            details.structure = structure
            try keep(ImportedText(title: item.title, author: item.author, body: oldBody,
                                  details: details, assets: recovered), for: id)
        }
        details.missingImages = missing + stillUnreadable
        return details
    }

    nonisolated private static func sameFigure(_ left: Figure, _ right: Figure) -> Bool {
        guard left.at == right.at, let identity = left.identity else { return false }
        return identity == right.identity && left.sourceIndex == right.sourceIndex
    }

    nonisolated private static func isReadableImage(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 32,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) != nil else { return false }
        return CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    }

    func book(_ item: LibraryItem) async throws -> (Book, Details) {
        await refreshIfStale(item)
        let files = files, id = item.id
        return try await Task.detached { try files.load(id) }.value
    }

    func item(_ id: UUID) -> LibraryItem? { items.first { $0.id == id } }

    func position(of id: UUID) -> Int { items.first { $0.id == id }?.position ?? 0 }

    func setPosition(_ position: Int, of id: UUID, units: Int = 0, seconds: Double = 0) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].position != position || units > 0 else { return }
        items[i].position = position
        if units > 0 {
            items[i].reading = items[i].reading ?? Reading()
            items[i].reading?.add(units: units, seconds: seconds)
            readingLog.add(Spent(units: units, seconds: seconds), book: id.uuidString, on: Day(Date()))
            saveLog()
        }
        save()
    }

    /// Moves the text to the top of the list.
    func opened(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        var item = items.remove(at: i)
        item.opened = Date()
        items.insert(item, at: 0)
        save()
    }

    /// Puts a new reading of a book in the place of the old one, moves the book to the top, and saves the list. The place moves with the
    /// words (`BookUpgrade.position`); `id` and the reading statistics stay. A failure leaves the book as it was.
    @discardableResult
    func upgrade(_ old: LibraryItem, with prepared: BookUpgrade) throws -> LibraryItem {
        guard var item = item(old.id) else {
            files.discard(prepared.staging)
            throw CocoaError(.fileNoSuchFile)
        }
        // Sync may have moved the place while the new reading was made.
        if item.position != prepared.from, let new = files.text(in: prepared.staging, of: item.id),
           let before = try? String(contentsOf: files.file(item.id), encoding: .utf8) {
            item.position = Upgrade.position(item.position, from: before, to: new)
        } else {
            item.position = prepared.position
        }
        item.length = prepared.length
        item.opened = Date()
        try files.replace(prepared.staging) { try persist([item] + items.filter { $0.id != item.id }) }
        Cover.forget()
        return item
    }

    func delete(_ id: UUID) {
        do {
            try persist(items.filter { $0.id != id })
            removeFiles(id)
        } catch { Log.info("library deletion not saved: \(error)") }
    }

    // MARK: Sync

    /// Adds a book that came from another device: moves its files in and saves the list. All or nothing.
    func insert(_ item: LibraryItem, moving moves: [(from: URL, to: URL)]) throws {
        do {
            for move in moves { try FileManager.default.moveItem(at: move.from, to: move.to) }
            try persist(sorted(item, into: items))
        } catch {
            removeFiles(item.id)
            throw error
        }
    }

    /// The place another device had. The book moves up the list to when it was open there.
    func follow(_ id: UUID, to position: Int, opened: Date) {
        guard var item = item(id) else { return }
        // A book never read here takes the other device's time, also an earlier one.
        if opened > item.opened || item.position == 0 { item.opened = opened }
        item.position = position
        do { try persist(sorted(item, into: items.filter { $0.id != id })) } catch { Log.info("place not saved: \(error)") }
    }

    func rename(_ id: UUID, title: String, author: String?) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].title = title
        items[i].author = author
        save()
    }

    /// The list is newest first.
    private func sorted(_ item: LibraryItem, into list: [LibraryItem]) -> [LibraryItem] {
        var list = list
        list.insert(item, at: list.firstIndex { $0.opened < item.opened } ?? list.endIndex)
        return list
    }

    private func removeFiles(_ id: UUID) {
        files.removeAll(id)
        Cover.forget()
    }

    private func persist(_ next: [LibraryItem]) throws {
        try JSONEncoder().encode(next).write(to: list, options: .atomic)
        items = next
        onChange?()
    }

    private func saveLog() {
        do { try JSONEncoder().encode(readingLog).write(to: days, options: .atomic) } catch { Log.info("days not saved: \(error)") }
    }

    private func save() {
        do { try persist(items) } catch { Log.info("library not saved: \(error)") }
    }
}

private enum ArticleMediaError: LocalizedError {
    case unavailable, changed, invalidAsset

    var errorDescription: String? {
        switch self {
        case .unavailable: "This article is no longer available."
        case .changed: "The page has changed since you saved it. Your saved article is still available."
        case .invalidAsset: "An article image could not be saved."
        }
    }
}
