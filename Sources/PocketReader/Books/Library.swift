import AppKit
import Foundation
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
    private let folder: URL
    private var list: URL { folder.appendingPathComponent("library.json") }

    init(folder: URL = Settings.supportDirectory.appendingPathComponent("Library", isDirectory: true)) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: list), let saved = try? JSONDecoder().decode([LibraryItem].self, from: data) { items = saved }
    }

    private func file(_ id: UUID, _ type: String = "txt") -> URL { folder.appendingPathComponent("\(id).\(type)") }
    func cover(_ id: UUID) -> URL { file(id, "jpg") }

    /// A text that is already here keeps its place, and only gets the cover and chapters of the file.
    func add(_ imported: ImportedText) throws -> LibraryItem {
        if let old = items.first(where: { $0.length == imported.body.utf16.count && (try? String(contentsOf: file($0.id), encoding: .utf8)) == imported.body }) {
            try keep(imported, for: old.id)
            opened(old.id)
            return items[0]
        }
        let item = LibraryItem(title: imported.title, author: imported.author, length: imported.body.utf16.count)
        try imported.body.write(to: file(item.id), atomically: true, encoding: .utf8)
        try keep(imported, for: item.id)
        items.insert(item, at: 0)
        save()
        return item
    }

    private func keep(_ imported: ImportedText, for id: UUID) throws {
        try JSONEncoder().encode(imported.details).write(to: file(id, "json"), options: .atomic)
        if let cover = imported.cover.flatMap({ Cover.jpeg($0, side: 1200) }) {
            try cover.write(to: self.cover(id), options: .atomic)
            Cover.forget()
        }
    }

    func book(_ item: LibraryItem) async throws -> (Book, Details) {
        let url = file(item.id), details = file(item.id, "json")
        return try await Task.detached {
            (Book(try String(contentsOf: url, encoding: .utf8)),
             (try? JSONDecoder().decode(Details.self, from: Data(contentsOf: details))) ?? Details())
        }.value
    }

    func item(_ id: UUID) -> LibraryItem? { items.first { $0.id == id } }

    func position(of id: UUID) -> Int { items.first { $0.id == id }?.position ?? 0 }

    func setPosition(_ position: Int, of id: UUID, units: Int = 0, seconds: Double = 0) {
        guard let i = items.firstIndex(where: { $0.id == id }), items[i].position != position || units > 0 else { return }
        items[i].position = position
        if units > 0 { items[i].reading = items[i].reading ?? Reading(); items[i].reading?.add(units: units, seconds: seconds) }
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

    func delete(_ id: UUID) {
        items.removeAll { $0.id == id }
        for type in ["txt", "json", "jpg"] { try? FileManager.default.removeItem(at: file(id, type)) }
        Cover.forget()
        save()
    }

    private func save() {
        do { try JSONEncoder().encode(items).write(to: list, options: .atomic) } catch { Log.info("library: not saved: \(error)") }
    }
}
