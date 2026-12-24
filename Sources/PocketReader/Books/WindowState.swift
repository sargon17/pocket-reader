import Foundation
import ReaderCore

/// Everything the drawn window shows except the page text and the word (ui/CONTRACT.md), with every label
/// ready to show. Blood does no formatting: the strings here are the ones the SwiftUI views showed.
struct WindowState: Encodable, Equatable {
    struct Item: Encodable, Equatable {
        var id: String
        var title: String
        var author: String?
        var detail: String
        var cover: String?
        /// How far, 0 to 1: the home view's Continue card picks the first text started and not finished.
        var progress: Double
    }

    struct Empty: Encodable, Equatable {
        var title: String
        var body: String
    }

    struct Number: Encodable, Equatable {
        var value: String
        var label: String
    }

    struct Chapter: Encodable, Equatable {
        var title: String
        var page: String
        var level: Int
        var current: Bool
    }

    struct Contents: Encodable, Equatable {
        var open: Bool
        var numbers: [Number]
        var chapters: [Chapter]
        var empty: String
    }

    struct ReaderState: Encodable, Equatable {
        var title: String
        var subtitle: String
        var loaded: Bool
        var look: String
        var playing: Bool
        var loading: Bool
        var follows: Bool
        var voiceOn: Bool
        var progress: Double
        var pageLabel: String
        var timeLeft: String
        var speed: String
        var word: String
        /// The word split at its focus letter (Words.focusIndex), as the one-word view shows it.
        var before: String
        var letter: String
        var after: String
        var cover: String?
        var notice: String?
        var hasPreviousChapter: Bool
        var hasNextChapter: Bool
        var contents: Contents
    }

    var items: [Item]
    var selection: String?
    var importing: Bool
    var dropTarget: Bool
    var empty: Empty
    var reader: ReaderState?
    var credits: String?
    /// Whether the sidebar shows (ReadingSettings.sidebarShown).
    var sidebarShown: Bool
    /// A native menu, the open panel or a sheet is up, or the window is not key: the reader's header and
    /// control bar stay (focus while listening, ui/CONTRACT.md).
    var chromeHeld: Bool

    /// The JSON Blood takes, or nil (logged) when it can't be made: the caller keeps the last good one.
    func json() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        do { return try encoder.encode(self) } catch {
            Log.info("ui: the window state did not encode: \(error)")
            return nil
        }
    }
}

/// What only the window knows: open panels, the scrub thumb, a drag over the window.
struct WindowViewState: Equatable {
    var contentsOpen = false
    var creditsOpen = false
    /// 0...1 while the scrubber is dragged: the labels show the target.
    var scrubbing: Double?
    var dropTarget = false
    /// A native menu of the window is open (it runs its own event loop).
    var menuOpen = false
    /// A sheet (the open panel, an alert) is on the window, or the window is not key.
    var windowHeld = false

    var chromeHeld: Bool { menuOpen || windowHeld }
}

@MainActor
extension WindowState {
    static let emptyBody = "Paste a text, or open a PDF, EPUB, text or Markdown file. You can also drop a file here."

    /// The state of the window, from the library, the open text and the settings.
    static func make(library: Library, selection: UUID?, reader: Reader?, importing: Bool, settings: ReadingSettings,
                     view: WindowViewState, credits: String, cover: ((LibraryItem) -> String?)? = nil) -> WindowState {
        let cover = cover ?? { coverFile(library.cover($0.id)) }
        return WindowState(
            items: library.items.map { item in
                Item(id: item.id.uuidString, title: item.title, author: item.author, detail: detail(item, settings: settings),
                     cover: cover(item), progress: item.progress.isFinite ? min(max(item.progress, 0), 1) : 0)
            },
            selection: selection?.uuidString,
            importing: importing,
            dropTarget: view.dropTarget,
            empty: Empty(title: library.items.isEmpty ? "Nothing to read yet" : "Pick a text", body: emptyBody),
            reader: reader.map { readerState($0, library: library, settings: settings, view: view, cover: cover(library.item($0.item.id) ?? $0.item)) },
            credits: view.creditsOpen ? credits : nil,
            sidebarShown: settings.sidebarShown,
            chromeHeld: view.chromeHeld)
    }

    /// The cover file's path, when it is there.
    static func coverFile(_ url: URL) -> String? {
        FileManager.default.fileExists(atPath: url.path) ? url.path : nil
    }

    /// How far, and how long is left. The title is enough for a text not started. (The library row.)
    static func detail(_ item: LibraryItem, settings: ReadingSettings) -> String {
        if item.progress >= 1 { return "Finished" }
        let left = settings.seconds(for: item.length - item.position).readingTime
        return item.position == 0 ? left : "\(Int(item.progress * 100))% · \(left) left"
    }

    /// "1.5×": the speed of the voice. Without the voice, "250 wpm".
    static func speed(voiceOn: Bool, rate: Float, pace: Double) -> String {
        voiceOn ? times(rate) : "\(Int(pace)) wpm"
    }

    static func times(_ rate: Float) -> String { Double(rate).formatted(.number.precision(.fractionLength(0...2))) + "×" }

    private static func readerState(_ reader: Reader, library: Library, settings: ReadingSettings, view: WindowViewState, cover: String?) -> ReaderState {
        let length = reader.book.length
        let page = reader.pages.number(at: view.scrubbing.map { Int($0 * Double(length)) } ?? (reader.atEnd ? length : reader.word.offset))
        let left = view.scrubbing.map { settings.seconds(for: Int((1 - $0) * Double(length))) } ?? reader.timeLeft
        let word = reader.word.text, focus = Words.focusIndex(word)
        // JSON has no NaN or infinity: a length of 0 must not make the state unsendable.
        let progress = view.scrubbing ?? reader.progress
        return ReaderState(
            title: reader.item.title,
            subtitle: reader.chapter.map { reader.chapters[$0].title } ?? reader.item.author ?? "",
            loaded: !reader.book.paragraphs.isEmpty,
            look: settings.look.rawValue,
            playing: reader.isPlaying,
            loading: reader.isLoading,
            follows: reader.followsWord,
            voiceOn: settings.voiceOn,
            progress: progress.isFinite ? min(max(progress, 0), 1) : 0,
            pageLabel: "Page \(page) of \(reader.pages.count)",
            timeLeft: reader.atEnd && view.scrubbing == nil ? "Finished" : "\(left.readingTime) left",
            speed: speed(voiceOn: settings.voiceOn, rate: settings.rate, pace: settings.pace),
            word: word,
            before: String(word.prefix(focus)),
            letter: String(word.dropFirst(focus).prefix(1)),
            after: String(word.dropFirst(focus + 1)),
            cover: cover,
            notice: reader.message,
            hasPreviousChapter: reader.previousChapter != nil,
            hasNextChapter: reader.nextChapter != nil,
            contents: contents(reader, library: library, open: view.contentsOpen))
    }

    /// The chapters, and how much and how fast was read. (ContentsView.)
    private static func contents(_ reader: Reader, library: Library, open: Bool) -> Contents {
        let reading = library.item(reader.item.id)?.reading, length = reader.pages.length
        let page = reader.pages.number(at: reader.atEnd ? reader.book.length : reader.word.offset)
        let current = reader.chapter
        return Contents(
            open: open,
            numbers: [
                Number(value: "\(page)", label: "of \(reader.pages.count) pages"),
                Number(value: (Double(reading?.today ?? 0) / length).formatted(.number.precision(.fractionLength(0))), label: "read today"),
                Number(value: reading?.pace.map { ($0 / length).formatted(.number.precision(.fractionLength(0))) } ?? "–", label: "pages an hour"),
            ],
            chapters: reader.chapters.indices.map { i in
                let chapter = reader.chapters[i]
                return Chapter(title: chapter.title, page: "\(reader.pages.number(at: chapter.start))", level: chapter.level, current: i == current)
            },
            empty: "No chapters in this text.")
    }
}

/// The makers of the voices and the software, for the credits overlay. The licence of the voices asks for this.
enum Credits {
    static let text = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md", subdirectory: "Licenses")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }.map { Markdown.text($0).replacingOccurrences(of: "\n", with: "\n\n") }
        ?? "The credits are in THIRD_PARTY_NOTICES.md, next to the app's source."
}

extension Double {
    /// "2 h 10 min", "4 min", "less than 1 min".
    var readingTime: String {
        let minutes = Int((self / 60).rounded())
        return minutes < 1 ? "less than 1 min" : minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }
}
