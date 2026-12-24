import Foundation

/// How far a text has been read.
enum ReadStatus { case new, reading, finished }

extension LibraryItem {
    var status: ReadStatus { progress >= 1 ? .finished : position > 0 ? .reading : .new }

    /// A saved web article; everything else is a book.
    var isArticle: Bool { articleURLs?.first != nil }
    var percent: Int { Int(progress * 100) }

    /// "4 h 24 min", for what is still to read: the whole text when it is new.
    @MainActor var timeLeft: String { ReadingSettings.shared.seconds(for: length - position).readingTime }

    /// "39%, 4 h 24 min left", or how long it takes when it is new.
    @MainActor var detail: String {
        switch status {
        case .finished: "Finished"
        case .new: timeLeft
        case .reading: "\(percent)%, \(timeLeft) left"
        }
    }
}

extension Library {
    var books: [LibraryItem] { items.filter { !$0.isArticle } }
    var articles: [LibraryItem] { items.filter(\.isArticle) }

    /// The book opened most recently that is started and not finished.
    var continuing: LibraryItem? { books.first { $0.status == .reading } }
}
