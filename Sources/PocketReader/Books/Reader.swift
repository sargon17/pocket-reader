import AppKit
import AVFoundation
import MediaPlayer
import Observation
import ReaderCore
import SwiftUI

/// What is on screen. The voice is a separate choice; with the cover there is only the voice.
enum Look: String, CaseIterable, Identifiable {
    case page, word, cover
    var id: Self { self }
    var label: String { switch self { case .page: "Page"; case .word: "One Word"; case .cover: "Cover" } }
    var symbol: String { switch self { case .page: "text.alignleft"; case .word: "character.cursor.ibeam"; case .cover: "book.closed" } }
    var key: KeyEquivalent { switch self { case .page: "1"; case .word: "2"; case .cover: "3" } }
}

/// What the user chose, for all texts. The speed and the voice are the ones of the menu bar.
@Observable @MainActor
final class ReadingSettings {
    static let shared = ReadingSettings()
    static let rates: [Float] = [1, 1.25, 1.5, 1.75, 2]
    static let paces: [Double] = [150, 200, 250, 300, 350, 400, 500, 600]
    static let sizes: [Double] = [15, 17, 19, 21, 24, 28, 32]

    private let store = UserDefaults.standard
    /// Without the voice the words move by themselves, so there must be words to see: never off with the cover.
    var voiceOn: Bool { didSet {
        store.set(voiceOn, forKey: "voiceOn")
        if !voiceOn, look == .cover { look = textLook }
    } }
    var look: Look { didSet {
        store.set(look.rawValue, forKey: "look")
        if look != .cover { textLook = look } else if !voiceOn { voiceOn = true }
    } }
    /// The last look with text.
    private var textLook: Look { didSet { store.set(textLook.rawValue, forKey: "textLook") } }
    /// Words a minute without the voice.
    var pace: Double { didSet { store.set(pace, forKey: "pace") } }
    var textSize: Double { didSet { store.set(textSize, forKey: "textSize") } }
    var theme: PageTheme { didSet { store.set(theme.rawValue, forKey: "theme") } }
    var font: PageFont { didSet { store.set(font.rawValue, forKey: "font") } }
    var spacing: PageSpacing { didSet { store.set(spacing.rawValue, forKey: "spacing") } }
    var margins: PageMargins { didSet { store.set(margins.rawValue, forKey: "margins") } }
    /// The section the library's page shows.
    var section: HomeSection { didSet { store.set(section.rawValue, forKey: "librarySection") } }
    /// Read books with the Mac voice instead of Pocket TTS.
    var systemVoice: Bool { didSet { store.set(systemVoice, forKey: "bookSystemVoice") } }
    /// Whether the library window shows its sidebar (⌃⌘S, View > Show Sidebar, the toolbar button).
    var sidebarShown: Bool { didSet { store.set(sidebarShown, forKey: "sidebarShown") } }

    private init() {
        voiceOn = store.object(forKey: "voiceOn") as? Bool ?? true
        let saved = store.string(forKey: "look").flatMap(Look.init) ?? .page
        look = saved
        textLook = store.string(forKey: "textLook").flatMap(Look.init) ?? (saved == .cover ? .page : saved)
        pace = store.object(forKey: "pace") as? Double ?? 250
        textSize = store.object(forKey: "textSize") as? Double ?? 19
        theme = store.string(forKey: "theme").flatMap(PageTheme.init) ?? .auto
        font = store.string(forKey: "font").flatMap(PageFont.init) ?? .newYork
        spacing = store.string(forKey: "spacing").flatMap(PageSpacing.init) ?? .normal
        margins = store.string(forKey: "margins").flatMap(PageMargins.init) ?? .normal
        section = store.string(forKey: "librarySection").flatMap(HomeSection.init) ?? .books
        systemVoice = store.bool(forKey: "bookSystemVoice")
        sidebarShown = store.object(forKey: "sidebarShown") as? Bool ?? true
    }

    /// Speed of the voice, shared with the menu bar.
    var rate: Float {
        get { AppState.shared.speaker.speed }
        set { AppState.shared.speaker.speed = newValue }
    }

    /// Seconds to read `units` of text, with or without the voice. 5.4 characters a word with its space.
    func seconds(for units: Int) -> Double {
        voiceOn ? Double(units) * 0.059 / Double(rate) : Double(units) / 5.4 / pace * 60
    }
}

/// One open text: where the reader is, and what moves them on (the voice, or a clock without it).
@Observable @MainActor
final class Reader {
    let item: LibraryItem
    private(set) var book = Book("")
    /// Goes up when the pictures of the page changed.
    private(set) var pageRevision = 0
    private(set) var hasMissingImages = false
    private var hasArticleSource = false
    private(set) var retryingImages = false
    private(set) var chapters: [Chapter] = []
    /// Headings, lists, quotes, emphasis, figures and notes of the text, cut down to what lines up with it; nil for a flat book.
    private(set) var structure: Structure?
    private(set) var pages = Pages(starts: [], textLength: 0)
    /// The word on screen. Its offset is the position that is saved.
    private(set) var word = Token(text: "", offset: 0, length: 0)
    private(set) var isPlaying = false
    private(set) var atEnd = false
    /// The page follows the word until the user scrolls away.
    var followsWord = true
    var message: String?
    let speaker = BookSpeaker()

    var isLoading: Bool { isPlaying && settings.voiceOn && speaker.state == .loading }
    /// Until the text is loaded, the place from the library, so the controls do not start at zero.
    var progress: Double { book.paragraphs.isEmpty ? item.progress : atEnd ? 1 : Double(word.offset) / Double(max(book.length, 1)) }
    var timeLeft: Double { settings.seconds(for: Int((1 - progress) * Double(book.paragraphs.isEmpty ? item.length : book.length))) }

    private let library: Library
    private let settings = ReadingSettings.shared
    private var clock: Task<Void, Never>?
    private var lastSave = Date.distantPast
    /// The place this reader last saved or took from the library. A reader that has not moved writes nothing, so it
    /// cannot put an old place over one that came from another device.
    private var kept: Int?
    private var here: Int { atEnd ? book.length : word.offset }
    /// Read since the last save, and when the last word came.
    private var read = (units: 0, seconds: 0.0)
    private var lastWord: Date?
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    @ObservationIgnored private var awake: NSObjectProtocol?
    /// The words of the paragraph the reader is in.
    @ObservationIgnored private var line: (index: Int, words: [Token]) = (-1, [])
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init(item: LibraryItem, library: Library) {
        self.item = item
        self.library = library
        speaker.onWord = { [weak self] offset in self?.readOn(to: offset) }
        speaker.onEnd = { [weak self] in self?.finished() }
        speaker.onError = { [weak self] error in self?.voiceFailed(error) }
    }

    func open() async {
        library.openReader = self
        guard book.paragraphs.isEmpty else { return }
        do {
            let (book, details) = try await library.book(item)
            pages = Pages(starts: details.pages, textLength: book.length)
            chapters = details.chapters
            self.book = book
            updatePage(details)
            artwork = await Cover.load(library.cover(item.id), side: 600).map(Self.artwork)
            // A book not started opens where its body begins; the front matter stays above it.
            let place = library.position(of: item.id)
            lastSave = Date() // opening a book does not move its place
            move(to: place > 0 ? place : structure?.start ?? 0)
            kept = here
            library.opened(item.id)
            listenToSystem()
        } catch {
            Log.info("book: text not readable: \(error)")
            message = "This text could not be opened."
        }
    }

    private func updatePage(_ details: Details) {
        structure = details.structure?.validated(for: book)
        pageRevision += 1
        hasMissingImages = (details.missingImages ?? 0) > 0
        hasArticleSource = details.source != nil
    }

    func figureUnavailable() {
        if hasArticleSource, !hasMissingImages { hasMissingImages = true }
    }

    func retryImages() async {
        guard !retryingImages else { return }
        retryingImages = true
        defer { retryingImages = false }
        do {
            updatePage(try await library.retryImages(item.id))
            message = hasMissingImages ? "Some article images are still unavailable." : nil
        } catch {
            message = "Article images could not be downloaded."
        }
    }

    func figureFile(_ figure: Figure) -> URL { library.asset(item.id, figure.asset) }

    func close() {
        pause()
        save()
        speaker.stop()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        remoteControls(on: false)
        if library.openReader === self { library.openReader = nil }
        library.onChange?() // sync may have waited for the book to close
    }

    /// Another device's place, while this book is open. False when the reading here wins: the voice or the pacing is
    /// running, or the reader moved and has not saved it yet. False also while the text loads: a newer parser may be
    /// moving the old place just then, and the round after `opened` brings this one again.
    func follow(to offset: Int) -> Bool {
        guard !isPlaying, let kept else { return false }
        if here != kept {
            save()
            return false
        }
        speaker.stop() // or Play would go on from the old place
        clock?.cancel()
        lastSave = Date()
        move(to: offset)
        self.kept = here
        followsWord = true
        updateNowPlaying()
        return true
    }

    // MARK: Moving

    /// The words of a paragraph. The current one is kept, because this runs for every word.
    private func words(in index: Int) -> [Token] {
        if line.index != index { line = (index, Words.tokens(book.paragraphs[index].text, from: book.paragraphs[index].start)) }
        return line.words
    }

    private func token(at offset: Int) -> Token? {
        guard !book.paragraphs.isEmpty else { return nil }
        let words = words(in: book.paragraph(at: offset))
        return words.isEmpty ? nil : words[words.lastIndex(notAfter: offset) { $0.offset }]
    }

    private func show(_ offset: Int) {
        guard word.text.isEmpty || offset != word.offset, let token = token(at: offset) else { return }
        word = token
        if Date().timeIntervalSince(lastSave) > 3 { save() }
    }

    /// The next word by itself, not by a jump: this is what counts as read.
    private func readOn(to offset: Int) {
        guard offset != word.offset else { return }
        let now = Date(), step = offset - word.offset
        if let lastWord, step > 0, step < 500 {
            read.units += step
            read.seconds += min(now.timeIntervalSince(lastWord), 5) // a stop in between does not count
        }
        lastWord = now
        let before = chapter
        show(offset)
        if chapter != before { updateNowPlaying() }
    }

    private func move(to offset: Int) {
        lastWord = nil
        atEnd = book.length > 0 && offset >= book.length
        show(min(max(offset, 0), max(book.length - 1, 0)))
    }

    /// Goes to a place in the text, and reads on from there when it was reading.
    func jump(to offset: Int) {
        let wasPlaying = isPlaying
        stopMoving()
        move(to: offset)
        followsWord = true
        save()
        if wasPlaying, !atEnd { play() } else { isPlaying = false; updateNowPlaying() }
    }

    func back() { jump(to: book.sentence(before: atEnd ? book.length : word.offset)) }
    func forward() { jump(to: book.sentence(after: word.offset)) }

    // MARK: Chapters

    /// The chapter being read, or nothing before the first one.
    var chapter: Int? {
        let i = chapters.lastIndex(notAfter: word.offset) { $0.start }
        return chapters.indices.contains(i) && chapters[i].start <= word.offset ? i : nil
    }
    var nextChapter: Chapter? { chapters.first { $0.start > word.offset } }
    /// Like the back button of a music player: first to the start of this chapter, then to the one before.
    var previousChapter: Chapter? {
        chapters.last { $0.start < word.offset - 200 } ?? chapters.last { $0.start < word.offset }
    }

    private func save() {
        // Standing at the start of a book that was never read is not a place: the library keeps showing it as new.
        if library.position(of: item.id) == 0, !atEnd, word.offset == (structure?.start ?? 0), read.units == 0 { return }
        // Without `kept` the reader has not gone to its place yet.
        guard !book.paragraphs.isEmpty, kept != nil, here != kept || read.units > 0 else { return }
        lastSave = Date()
        kept = here
        library.setPosition(here, of: item.id, units: read.units, seconds: read.seconds)
        read = (0, 0)
    }

    // MARK: Playing

    func toggle() { isPlaying ? pause() : play() }

    func play() {
        guard !book.paragraphs.isEmpty else { return }
        if atEnd { move(to: 0) }
        // One voice at a time: the menu bar stops when a book starts.
        AppState.shared.speaker.stop()
        isPlaying = true
        followsWord = true
        message = nil
        keepAwake()
        if !settings.voiceOn { startClock() } else if !speaker.resume() {
            speaker.rate = settings.rate
            speaker.play(book, from: word.offset, voice: voice(), pauses: headingPauses)
        }
        updateNowPlaying()
    }

    /// The voice to read with. Michael stands in for a voice that is still downloading.
    private func voice() -> any SpeechVoice {
        let state = AppState.shared
        guard !settings.systemVoice, state.engine.status == .ready,
              let file = state.voiceFile(state.voice) ?? state.voices.fileURL(for: Settings.defaultVoice) else {
            if !settings.systemVoice { message = "The Pocket TTS voice is not ready. Reading with the Mac voice." }
            return SystemVoice()
        }
        if Blue.isBlue(state.voice), state.blue.status != .ready {
            message = "\(Blue.name(state.voice)) is not downloaded yet. Reading with \(state.voices.name(of: Settings.defaultVoice))."
        }
        return PocketVoice(engine: state.engine, file: file)
    }

    /// The Mac stays awake while there are words to follow, and does not sleep during a reading.
    func keepAwake() {
        if let awake { ProcessInfo.processInfo.endActivity(awake); self.awake = nil }
        guard isPlaying else { return }
        let options: ProcessInfo.ActivityOptions = settings.look == .cover ? .idleSystemSleepDisabled : [.idleSystemSleepDisabled, .idleDisplaySleepDisabled]
        awake = ProcessInfo.processInfo.beginActivity(options: options, reason: "Reading aloud")
    }

    func pause() {
        guard isPlaying else { return }
        lastWord = nil
        clock?.cancel()
        speaker.pause()
        isPlaying = false
        keepAwake()
        save()
        updateNowPlaying()
    }

    private func stopMoving() {
        clock?.cancel()
        speaker.stop()
    }

    /// After a change of way or voice: carry on from the same word.
    func restart() {
        let wasPlaying = isPlaying
        stopMoving()
        isPlaying = false
        if wasPlaying { play() }
    }

    /// The chosen voice came or went: a reading goes on with it from the same word.
    func voiceArrived() {
        if settings.voiceOn, !settings.systemVoice { restart() }
    }

    func rateChanged() {
        speaker.rate = settings.rate
        updateNowPlaying()
    }

    /// Words without the voice, each for its own time. Deadlines add up, so the pace does not drift.
    private func startClock() {
        clock?.cancel()
        clock = Task { [weak self] in
            var deadline = ContinuousClock.now
            while let self, !Task.isCancelled {
                deadline += .seconds(Words.seconds(self.word.text, wordsPerMinute: self.settings.pace))
                try? await Task.sleep(until: deadline, tolerance: .zero)
                guard !Task.isCancelled else { return }
                guard let next = self.nextWord() else { self.finished(); return }
                self.readOn(to: next)
            }
        }
    }

    private func nextWord() -> Int? {
        var index = book.paragraph(at: word.offset)
        if let next = words(in: index).first(where: { $0.offset > word.offset }) { return next.offset }
        while index + 1 < book.paragraphs.count {
            index += 1
            if let first = words(in: index).first { return first.offset }
        }
        return nil
    }

    private func finished() {
        atEnd = true
        isPlaying = false
        keepAwake()
        save()
        updateNowPlaying()
    }

    private func voiceFailed(_ error: Error) {
        isPlaying = false
        guard !settings.systemVoice else {
            message = error.localizedDescription
            return updateNowPlaying()
        }
        settings.systemVoice = true
        play()
        message = "\(error.localizedDescription). Reading with the Mac voice."
    }

    // MARK: Media keys, Now Playing, the output device

    private func listenToSystem() {
        guard observers.isEmpty else { return }
        observers.append(NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            // The output changed (headphones out, another device) and the audio engine stopped: stop here, as Music does.
            MainActor.assumeIsolated { if let self, self.isPlaying, self.settings.voiceOn { self.pause(); self.speaker.stop() } }
        })
        remoteControls(on: true)
    }

    private func remoteControls(on: Bool) {
        let center = MPRemoteCommandCenter.shared()
        let actions: [(MPRemoteCommand, @MainActor (Reader) -> Void)] = [
            (center.playCommand, { if !$0.isPlaying { $0.play() } }), (center.pauseCommand, { $0.pause() }),
            (center.togglePlayPauseCommand, { $0.toggle() }),
            (center.previousTrackCommand, { $0.back() }), (center.nextTrackCommand, { $0.forward() })
        ]
        for (command, action) in actions {
            command.removeTarget(nil)
            guard on else { continue }
            command.addTarget { [weak self] event in
                guard let self else { return .noSuchContent }
                Log.info("book: media key \(event.command)")
                DispatchQueue.main.async { action(self) }
                return .success
            }
        }
        if !on {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
        }
    }

    private func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard settings.voiceOn else { center.nowPlayingInfo = nil; center.playbackState = .stopped; return }
        let perUnit = settings.seconds(for: 1) * Double(settings.rate) // at 1×; the system applies the rate
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.title,
            MPMediaItemPropertyPlaybackDuration: Double(book.length) * perUnit,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(atEnd ? book.length : word.offset) * perUnit,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(settings.rate) : 0
        ]
        info[MPMediaItemPropertyArtist] = item.author
        info[MPMediaItemPropertyAlbumTitle] = chapter.map { chapters[$0].title }
        info[MPMediaItemPropertyArtwork] = artwork
        center.nowPlayingInfo = info
        center.playbackState = isPlaying ? .playing : .paused
    }

    /// Not on the main actor: the system asks for the picture on its own queue.
    private nonisolated static func artwork(_ image: NSImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
}
