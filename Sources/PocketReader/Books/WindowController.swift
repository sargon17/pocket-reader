import AppKit
import PocketReaderUI
import ReaderCore

/// What the window shows on top of the logic: panels, sheets and menus. WindowView in the app, a recorder in tests.
@MainActor
protocol WindowPresenter: AnyObject {
    func openFile()
    func confirmDelete(_ item: LibraryItem)
    func showNote(_ note: Note, at point: CGPoint)
    func showPicture(_ url: URL, title: String?)
    /// Picture `index` of the page has its file now.
    func pictureReady(_ index: Int, _ url: URL)
    func showMenu(_ entries: [MenuEntry], at point: CGPoint)
    func showSync(_ sync: Sync)
    /// The window's own state changed: send the state again.
    func changed()
}

/// The drawn window's logic without the view: the state it shows, and what each command does to Books,
/// the Reader and the settings. No window needed, so `swift test` covers it (WindowControllerTests).
@MainActor
final class WindowController {
    let books: Books
    let settings: ReadingSettings
    let app: AppState
    weak var presenter: WindowPresenter?

    private(set) var local = WindowViewState() { didSet { if local != oldValue { presenter?.changed() } } }

    /// The book (Books.generation) react() last opened.
    private var openedBook: Int?
    /// Play on the Continue card: the text plays once it is open.
    private var playOnOpen = false
    /// The voice's speed the reader last heard of. It is shared with the menu bar, so it can change
    /// outside this window; the voice and the look change only here (perform).
    private var lastRate: Float?
    /// Whether each text's cover file is there, so building the state (once a word) reads no files.
    /// Checked again when the text is opened again (a new import can bring a cover).
    private var covers: [UUID: (opened: Date, path: String?)] = [:]
    /// The first picture of each article, looked up away from the main thread.
    private var pictures: [UUID: (opened: Date, path: String?)] = [:]
    /// The links Books had added when react() last looked.
    private var linksSeen = 0
    /// How the open text is set, and for which text and pictures that was made.
    private var page: (book: Int, revision: Int, structure: PageStructure)?

    init(books: Books, settings: ReadingSettings, app: AppState) {
        self.books = books
        self.settings = settings
        self.app = app
    }

    convenience init() { self.init(books: .shared, settings: .shared, app: .shared) }

    var overlayOpen: Bool { local.contentsOpen || local.creditsOpen }

    func setDropTarget(_ on: Bool) { local.dropTarget = on }

    /// Runs `body` (a native menu's own event loop) with the reader's chrome held up.
    func holdingChrome(_ body: () -> Void) {
        local.menuOpen = true
        defer { local.menuOpen = false }
        body()
    }

    /// A sheet is on the window, or it is not key: the reader's chrome stays.
    func setWindowHeld(_ held: Bool) { local.windowHeld = held }

    func state() -> WindowState {
        WindowState.make(library: books.library, selection: books.selection, reader: books.reader, importing: books.isImporting,
                         settings: settings, view: local, credits: Credits.text,
                         queue: ArticleQueue(pending: books.pending, errors: books.articleErrors, isFetching: books.isFetching),
                         cover: coverPath, picture: picturePath, sync: books.sync.map(SyncMark.init))
    }

    private func picturePath(_ item: LibraryItem) -> String? {
        // Only the posters show it.
        guard books.reader == nil, settings.section == .articles else { return nil }
        if let known = pictures[item.id], known.opened == item.opened { return known.path }
        pictures[item.id] = (item.opened, pictures[item.id]?.path)
        Task {
            guard let file = await books.library.articleThumbnail(item.id) else { return }
            pictures[item.id] = (item.opened, file.path)
            presenter?.changed()
        }
        return pictures[item.id]?.path
    }

    /// How the open text is set; nil until it is loaded, and for a text with no structure.
    func pageStructure() -> PageStructure? {
        guard let reader = books.reader, !reader.book.paragraphs.isEmpty, let structure = reader.structure else { return nil }
        if let page, page.book == books.generation, page.revision == reader.pageRevision { return page.structure }
        let made = PageStructure(book: reader.book, structure: structure, file: reader.figureFile)
        page = (books.generation, reader.pageRevision, made)
        return made
    }

    private func coverPath(_ item: LibraryItem) -> String? {
        if let known = covers[item.id], known.opened == item.opened { return known.path }
        let path = WindowState.coverFile(books.library.cover(item.id))
        covers[item.id] = (item.opened, path)
        return path
    }

    /// The window title, for ⌘-Tab, Mission Control and VoiceOver.
    var title: String { books.reader?.item.title ?? "Pocket Reader" }

    /// A new book: close the panels and open its text; a new speed from the menu bar: tell the reader.
    /// Call before building the state.
    func react() {
        if books.generation != openedBook {
            openedBook = books.generation
            local.contentsOpen = false
            local.scrubbing = nil
            let play = playOnOpen
            playOnOpen = false
            if let reader = books.reader { Task { await reader.open(); if play { reader.play() } } }
        }
        if books.linksAdded != linksSeen {
            linksSeen = books.linksAdded
            settings.section = .articles
            local.filter = .all
        }
        if let last = lastRate, last != settings.rate { books.reader?.rateChanged() }
        lastRate = settings.rate
    }

    // MARK: Commands

    func perform(_ command: WindowCommand) {
        let reader = books.reader
        switch command {
        case .jump(let offset):
            if let reader, offset >= 0, offset < reader.book.length { reader.jump(to: offset) }
        case .select(let id): books.selection = id
        case .playItem(let id):
            if books.selection == id, let reader { reader.play() } else {
                playOnOpen = true
                books.selection = id
            }
        case .paste: books.paste()
        case .openFile: presenter?.openFile()
        case .togglePlay: reader?.toggle()
        case .back: reader?.back()
        case .forward: reader?.forward()
        // The window is the only place the voice and the look change, so the reader hears of it here.
        case .toggleVoice:
            settings.voiceOn.toggle()
            reader?.restart()
        case .scrub(let place, let commit):
            if commit {
                local.scrubbing = nil
                if let reader { reader.jump(to: Int(place * Double(reader.book.length))) }
            } else {
                local.scrubbing = place
            }
        case .stopFollowing: if reader?.followsWord == true { reader?.followsWord = false }
        case .backToWord: reader?.followsWord = true
        case .menu(let kind, let point, let id):
            if let entries = menu(kind, id: id), !entries.isEmpty { presenter?.showMenu(entries, at: point) }
        case .toggleContents: if reader != nil { local.contentsOpen.toggle() }
        case .chapter(let index):
            if let reader, reader.chapters.indices.contains(index) {
                perform(.jump(reader.chapters[index].start))
                local.contentsOpen = false
            }
        case .dismiss:
            local.contentsOpen = false
            local.creditsOpen = false
        case .dismissNotice: reader?.message = nil
        case .previousChapter: if let chapter = reader?.previousChapter { perform(.jump(chapter.start)) }
        case .nextChapter: if let chapter = reader?.nextChapter { perform(.jump(chapter.start)) }
        case .textStep(let step):
            let sizes = ReadingSettings.sizes, i = sizes.lastIndex(notAfter: settings.textSize) { $0 }
            settings.textSize = sizes[min(max(i + step, 0), sizes.count - 1)]
        case .look(let look):
            let voiceOn = settings.voiceOn
            settings.look = look
            // The cover turns the voice on (ReadingSettings.look).
            if settings.voiceOn != voiceOn { reader?.restart() } else { reader?.keepAwake() }
        case .confirmDelete(let id):
            if let item = books.library.item(id) { presenter?.confirmDelete(item) }
        case .setRate(let rate): settings.rate = rate
        case .setPace(let pace): settings.pace = pace
        case .setTextSize(let size): settings.textSize = size
        case .pickVoice(let id):
            // A voice that is not on this Mac downloads; Michael reads until it is here.
            if id == WindowCommand.macVoice {
                settings.systemVoice = true
                reader?.restart()
            } else {
                app.selectVoice(id) { [settings, books] in
                    settings.systemVoice = false
                    books.reader?.restart()
                }
            }
        case .credits: local.creditsOpen = true
        case .toggleSidebar: settings.sidebarShown.toggle()
        case .note(let i, let point):
            if let notes = pageStructure()?.noteTexts, notes.indices.contains(i) { presenter?.showNote(notes[i], at: point) }
        case .figure(let i):
            if let reader, let (figure, url) = picture(i) {
                let caption = figure.caption.map { reader.book.paragraphs[reader.book.paragraph(at: $0)].text }
                presenter?.showPicture(url, title: caption ?? (figure.alt?.isEmpty == false ? figure.alt : nil) ?? reader.item.title)
            }
        case .figureShown(let i):
            guard let (figure, url) = picture(i), let region = figure.region else { return }
            let book = books.generation
            Task {
                await PictureCutter.shared.ensure(url, region)
                if books.generation == book { presenter?.pictureReady(i, url) }
            }
        case .figureFailed: reader?.figureUnavailable()
        case .retryImages: if let reader { Task { await reader.retryImages() } }
        case .section(let section):
            settings.section = section
            // The line about a failed import leads to it, whatever the filter was.
            if section == .articles, !books.pending.isEmpty { local.filter = .all }
        case .filter(let filter): local.filter = filter
        case .retryArticle(let id): books.fetchArticles(retrying: id)
        case .removeArticle(let id): books.removeArticle(id)
        case .statsDay(let i):
            let today = Day(Date()), day = StatsState.firstDay(today: today).adding(days: i)
            if day <= today { local.statsDay = local.statsDay == day ? nil : day }
        case .statsPeriod(let period):
            (local.statsPeriod, local.statsOffset, local.statsBar) = (period, 0, nil)
        case .statsStep(let step):
            (local.statsOffset, local.statsBar) = (min(local.statsOffset + step, 0), nil)
        case .statsBar(let i): local.statsBar = local.statsBar == i ? nil : i
        case .sync: if let sync = books.sync { presenter?.showSync(sync) }
        case .theme(let theme): settings.theme = theme
        case .font(let font): settings.font = font
        case .spacing(let spacing): settings.spacing = spacing
        case .margins(let margins): settings.margins = margins
        }
    }

    private func picture(_ index: Int) -> (Figure, URL)? {
        guard let reader = books.reader, let figures = pageStructure()?.pictures, figures.indices.contains(index) else { return nil }
        return (figures[index], reader.figureFile(figures[index]))
    }

    // MARK: Menus

    /// The items of a native menu (`PR_MENU_*`), as ReaderView and LibraryView had them. Nil: no menu.
    func menu(_ kind: UInt32, id: String?) -> [MenuEntry]? {
        let reader = books.reader
        switch kind {
        case PR_MENU_SPEED: // the voice has a speed, words without the voice have a pace
            if settings.voiceOn {
                return ReadingSettings.rates.map { MenuEntry(title: WindowState.times($0), checked: settings.rate == $0, command: .setRate($0)) }
            }
            return ReadingSettings.paces.map { MenuEntry(title: "\(Int($0)) words a minute", checked: settings.pace == $0, command: .setPace($0)) }
        case PR_MENU_SHOW:
            return Look.allCases.enumerated().map { i, look in
                MenuEntry(title: look.label, checked: settings.look == look, symbol: look.symbol, key: "\(i + 1)", command: .look(look))
            }
        case PR_MENU_OPTIONS:
            let current = settings.systemVoice ? WindowCommand.macVoice : app.voice
            let voices = app.voices.voices.map {
                MenuEntry(title: "\($0.name) · \(app.voices.availability(of: $0).label)", checked: current == $0.id, command: .pickVoice($0.id))
            } + [.separator,
                 MenuEntry(title: app.blue.menuTitle, checked: Blue.isBlue(current), submenu: Blue.voices.map {
                     MenuEntry(title: Blue.shortName($0), checked: current == $0, command: .pickVoice($0))
                 }),
                 .separator, MenuEntry(title: "Mac Voice", checked: current == WindowCommand.macVoice, command: .pickVoice(WindowCommand.macVoice))]
            let sizes = ReadingSettings.sizes.map { MenuEntry(title: "\(Int($0)) pt", checked: settings.textSize == $0, command: .setTextSize($0)) }
            return [MenuEntry(title: "Voice", submenu: voices), .separator,
                    MenuEntry(title: "Page Colour", submenu: PageTheme.allCases.map { MenuEntry(title: $0.label, checked: settings.theme == $0, command: .theme($0)) }),
                    MenuEntry(title: "Font", submenu: PageFont.allCases.map { MenuEntry(title: $0.label, checked: settings.font == $0, command: .font($0)) }),
                    MenuEntry(title: "Text Size", submenu: sizes),
                    MenuEntry(title: "Line Spacing", submenu: PageSpacing.allCases.map { MenuEntry(title: $0.label, checked: settings.spacing == $0, command: .spacing($0)) }),
                    MenuEntry(title: "Margins", submenu: PageMargins.allCases.map { MenuEntry(title: $0.label, checked: settings.margins == $0, command: .margins($0)) }), .separator,
                    MenuEntry(title: "Credits…", command: .credits)]
        case PR_MENU_ROW:
            guard let item = id.flatMap(UUID.init(uuidString:)).flatMap(books.library.item) else { return nil }
            return [MenuEntry(title: "Delete…", command: .confirmDelete(item.id))]
        case PR_MENU_BACK:
            return reader?.previousChapter.map { [MenuEntry(title: "Previous Chapter: \($0.title)", command: .jump($0.start))] }
        case PR_MENU_FORWARD:
            return reader?.nextChapter.map { [MenuEntry(title: "Next Chapter: \($0.title)", command: .jump($0.start))] }
        default: return nil
        }
    }
}
