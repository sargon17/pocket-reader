import Foundation
import ReaderCore

/// The library's page: Books, Articles or Stats.
enum HomeSection: String, CaseIterable { case books, articles, stats }

/// The filters of the articles, written as words.
enum ArticleFilter: String, CaseIterable {
    case all = "All", unread = "Unread", reading = "Reading", finished = "Finished"

    func matches(_ item: LibraryItem) -> Bool {
        switch self {
        case .all: true
        case .unread: item.status == .new
        case .reading: item.status == .reading
        case .finished: item.status == .finished
        }
    }
}

/// What the library's page shows (`home` in the window's state, ui/CONTRACT.md).
struct HomeState: Encodable, Equatable {
    struct Queued: Encodable, Equatable {
        var id: String
        var host: String
        var note: String
        var failed: Bool
    }

    var section: String
    var counts: [String]
    var filters: [String]
    var filter: Int
    var queue: [Queued]
    var queueLine: String?
    var empty: String?
    var stats: StatsState?
}

/// What the page needs from Books besides the library: the links on their way in.
struct ArticleQueue {
    var pending: [ArticleInbox.Entry] = []
    var errors: [UUID: String] = [:]
    var isFetching = false
}

@MainActor
extension HomeState {
    /// Nil while there is nothing to show: the window then says how to add a text.
    static func make(library: Library, queue: ArticleQueue, section: HomeSection, view: WindowViewState, today: Day = Day(Date())) -> HomeState? {
        guard !library.items.isEmpty || !queue.pending.isEmpty || !library.readingLog.isEmpty else { return nil }
        let failed = queue.pending.filter { queue.errors[$0.id] != nil }.count, waiting = queue.pending.count - failed
        var state = HomeState(section: section.rawValue, counts: [], filters: ArticleFilter.allCases.map(\.rawValue),
                              filter: ArticleFilter.allCases.firstIndex(of: view.filter) ?? 0, queue: [])
        if !queue.pending.isEmpty, section != .articles {
            state.queueLine = failed > 0 ? "\(failed) import\(failed == 1 ? "" : "s") failed · Show" : "\(waiting) article\(waiting == 1 ? "" : "s") importing · Show"
        }
        switch section {
        case .books:
            let books = library.books
            if books.isEmpty { state.empty = "Paste a text, or open a PDF, EPUB, text or Markdown file." } else {
                func count(_ status: ReadStatus) -> Int { books.filter { $0.status == status }.count }
                state.counts = ["Reading \(count(.reading))", "Up next \(count(.new))", "Finished \(count(.finished))"]
            }
        case .articles:
            state.queue = queue.pending.map { entry in
                let error = queue.errors[entry.id]
                return Queued(id: entry.id.uuidString, host: entry.url.host() ?? entry.url.absoluteString,
                              note: error ?? (queue.isFetching ? "Importing article…" : "Article queued"), failed: error != nil)
            }
            let articles = library.articles
            if queue.pending.isEmpty, !articles.contains(where: view.filter.matches) {
                state.empty = articles.isEmpty ? "Share a web article, or paste its link." : "Nothing here yet."
            }
        case .stats: state.stats = .make(library: library, view: view, today: today)
        }
        return state
    }
}

extension LibraryItem {
    /// A colour that stays the same for the same title.
    var hue: Double { Double(title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }) / 360 }

    /// "example.com": whose article it is.
    var publisher: String? { articleURLs?.first?.host()?.replacingOccurrences(of: "www.", with: "") }

    /// Under a poster: "Unread · 9 min", "37% read · 5 min left", "Finished · 9 min".
    @MainActor func posterLine(_ settings: ReadingSettings) -> String {
        switch status {
        case .finished: "Finished · \(settings.seconds(for: length).readingTime)"
        case .new: "Unread · \(settings.seconds(for: length - position).readingTime)"
        case .reading: "\(percent)% read · \(settings.seconds(for: length - position).readingTime) left"
        }
    }
}
