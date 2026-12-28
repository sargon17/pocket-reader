import AppKit
import PocketReaderUI
import ReaderCore
import XCTest
@testable import PocketReader

/// What each command does to Books, the Reader and the settings, and the native menus, without a window.
@MainActor
final class WindowControllerTests: XCTestCase {
    private final class Recorder: WindowPresenter {
        var opened = 0, deleting: [PocketReader.LibraryItem] = [], menus: [([MenuEntry], CGPoint)] = [], changes = 0
        var notes: [(Note, CGPoint)] = [], pictures: [(URL, String?)] = [], ready: [(Int, URL)] = []
        func openFile() { opened += 1 }
        var syncs = 0
        func showSync(_ sync: PocketReader.Sync) { syncs += 1 }
        func confirmDelete(_ item: PocketReader.LibraryItem) { deleting.append(item) }
        func showMenu(_ entries: [MenuEntry], at point: CGPoint) { menus.append((entries, point)) }
        func showNote(_ note: Note, at point: CGPoint) { notes.append((note, point)) }
        func showPicture(_ url: URL, title: String?) { pictures.append((url, title)) }
        func pictureReady(_ index: Int, _ url: URL) { ready.append((index, url)) }
        func changed() { changes += 1 }
    }

    private var folder: URL!
    private var books: Books!
    private var controller: WindowController!
    private var recorder: Recorder!
    private var saved: (voiceOn: Bool, look: Look, pace: Double, textSize: Double, systemVoice: Bool, rate: Float, sidebarShown: Bool)!
    private var savedPage: (section: HomeSection, theme: PageTheme, font: PageFont, spacing: PageSpacing, margins: PageMargins)!
    private let settings = ReadingSettings.shared
    private let text = "Chapter One\nIt was a fine day. The sun shone on the hills.\nChapter Two\nIt rained all night. Then it stopped."

    override func setUp() async throws {
        saved = (settings.voiceOn, settings.look, settings.pace, settings.textSize, settings.systemVoice, settings.rate, settings.sidebarShown)
        savedPage = (settings.section, settings.theme, settings.font, settings.spacing, settings.margins)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        books = Books(library: Library(folder: folder))
        controller = WindowController(books: books, settings: settings, app: .shared)
        recorder = Recorder()
        controller.presenter = recorder
    }

    override func tearDown() async throws {
        books.close()
        settings.voiceOn = saved.voiceOn
        settings.look = saved.look
        settings.pace = saved.pace
        settings.textSize = saved.textSize
        settings.systemVoice = saved.systemVoice
        settings.rate = saved.rate
        settings.sidebarShown = saved.sidebarShown
        (settings.section, settings.theme, settings.font) = (savedPage.section, savedPage.theme, savedPage.font)
        (settings.spacing, settings.margins) = (savedPage.spacing, savedPage.margins)
        try? FileManager.default.removeItem(at: folder)
    }

    /// A text with two chapters, open in the reader.
    private func open() async throws -> Reader {
        let second = (text as NSString).range(of: "Chapter Two").location
        var imported = try Importer.paste(text)
        imported.details.chapters = [Chapter(title: "Chapter One", start: 0, level: 0), Chapter(title: "Chapter Two", start: second, level: 0)]
        let item = try await books.library.add(imported)
        controller.perform(.select(item.id))
        let reader = try XCTUnwrap(books.reader)
        await reader.open()
        controller.react()
        return reader
    }

    /// Without a server there is no button; with one it opens the sheet.
    func testTheSyncButtonOpensItsSheet() throws {
        XCTAssertNil(controller.state().sync)
        controller.perform(.sync)
        XCTAssertEqual(recorder.syncs, 0)
        let sync = try XCTUnwrap(PocketReader.Sync(library: books.library, server: XCTUnwrap(URL(string: "http://127.0.0.1:9")),
                                                   keychain: SyncKeychain(service: "dev.pocketreader.tests.\(folder.lastPathComponent)")))
        controller = WindowController(books: Books(library: books.library, sync: sync), settings: settings, app: .shared)
        controller.presenter = recorder
        XCTAssertEqual(controller.state().sync, .off)
        controller.perform(.sync)
        XCTAssertEqual(recorder.syncs, 1)
    }

    func testSelectOpensAReaderAndTheStateShowsIt() async throws {
        let reader = try await open()
        XCTAssertEqual(books.selection, reader.item.id)
        XCTAssertEqual(controller.title, reader.item.title)
        let state = try XCTUnwrap(controller.state().reader)
        XCTAssertTrue(state.loaded)
        XCTAssertEqual(state.subtitle, "Chapter One")
        XCTAssertEqual(state.pageLabel, "Page 1 of \(reader.pages.count)")
        XCTAssertFalse(state.hasPreviousChapter)
        XCTAssertTrue(state.hasNextChapter)
        XCTAssertEqual(state.contents.chapters.map(\.title), ["Chapter One", "Chapter Two"])
        XCTAssertEqual(state.contents.chapters.map(\.current), [true, false])
        XCTAssertEqual(state.contents.numbers.map(\.label), ["of \(reader.pages.count) pages", "read today", "pages an hour"])
        XCTAssertEqual(state.contents.numbers.last?.value, "–", "no pace in the first minute")
        XCTAssertEqual(state.word, reader.word.text)
        controller.perform(.select(nil))
        XCTAssertNil(books.reader)
        XCTAssertEqual(controller.title, "Pocket Reader")
    }

    /// The whole reader object, as Blood gets it, for a known text and known settings.
    func testTheReaderJSONIsExactlyTheContract() async throws {
        settings.voiceOn = false
        settings.pace = 250
        settings.look = .page
        let reader = try await open()
        controller.perform(.forward)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(controller.state().json())) as? [String: Any])
        let object = try XCTUnwrap(json["reader"] as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["title", "subtitle", "loaded", "look", "playing", "loading", "follows", "voiceOn", "progress",
                                          "pageLabel", "timeLeft", "speed", "word", "before", "letter", "after", "hasPreviousChapter", "hasNextChapter", "missingImages", "fetchingImages",
                                          "contents"], "cover and notice are left out while null")
        XCTAssertEqual(object["title"] as? String, "Chapter One")
        XCTAssertEqual(object["subtitle"] as? String, "Chapter One")
        XCTAssertEqual(object["loaded"] as? Bool, true)
        XCTAssertEqual(object["look"] as? String, "page")
        XCTAssertEqual(object["playing"] as? Bool, false)
        XCTAssertEqual(object["loading"] as? Bool, false)
        XCTAssertEqual(object["follows"] as? Bool, true)
        XCTAssertEqual(object["voiceOn"] as? Bool, false)
        XCTAssertEqual(object["progress"] as? Double, Double(reader.word.offset) / Double(reader.book.length))
        XCTAssertEqual(object["pageLabel"] as? String, "Page 1 of 1")
        XCTAssertEqual(object["timeLeft"] as? String, "less than 1 min left")
        XCTAssertEqual(object["speed"] as? String, "250 wpm")
        XCTAssertEqual(object["word"] as? String, "It")
        // The focus is the 2nd letter of a 2-letter word.
        XCTAssertEqual([object["before"], object["letter"], object["after"]] as? [String], ["I", "t", ""])
        XCTAssertEqual(object["hasPreviousChapter"] as? Bool, true)
        XCTAssertEqual(object["hasNextChapter"] as? Bool, true)
        let contents = try XCTUnwrap(object["contents"] as? [String: Any])
        XCTAssertEqual(contents["open"] as? Bool, false)
        XCTAssertEqual(contents["empty"] as? String, "No chapters in this text.")
        XCTAssertEqual(contents["numbers"] as? [[String: String]], [["value": "1", "label": "of 1 pages"], ["value": "0", "label": "read today"],
                                                                    ["value": "–", "label": "pages an hour"]])
        XCTAssertEqual(contents["chapters"] as? [NSDictionary], [["title": "Chapter One", "page": "1", "level": 0, "current": true],
                                                                 ["title": "Chapter Two", "page": "1", "level": 0, "current": false]])
        controller.perform(.jump(reader.book.length - 1))
        controller.perform(.forward)
        let end = try XCTUnwrap(controller.state().reader)
        XCTAssertEqual(end.timeLeft, "Finished")
        XCTAssertEqual(end.progress, 1)
        XCTAssertEqual(end.pageLabel, "Page 1 of 1")
        settings.voiceOn = true
        settings.rate = 1.5
        XCTAssertEqual(controller.state().reader?.speed, WindowState.times(1.5))
    }

    func testMovingThroughTheText() async throws {
        let reader = try await open()
        controller.perform(.forward)
        XCTAssertGreaterThan(reader.word.offset, 0)
        let second = reader.chapters[1].start
        controller.perform(.nextChapter)
        XCTAssertEqual(reader.word.offset, second)
        XCTAssertEqual(controller.state().reader?.subtitle, "Chapter Two")
        controller.perform(.back)
        XCTAssertLessThan(reader.word.offset, second)
        controller.perform(.chapter(1))
        XCTAssertEqual(reader.word.offset, second)
        controller.perform(.jump(3))
        XCTAssertEqual(reader.word.offset, 0, "a click in a word goes to its start")
        controller.perform(.jump(-1))
        controller.perform(.jump(reader.book.length + 5))
        XCTAssertEqual(reader.word.offset, 0, "outside the text: nothing")
        controller.perform(.chapter(9))
        XCTAssertEqual(reader.word.offset, 0)
    }

    func testScrubbingShowsTheTargetAndGoesThereOnRelease() async throws {
        let reader = try await open()
        controller.perform(.scrub(0.5, commit: false))
        XCTAssertEqual(controller.local.scrubbing, 0.5)
        XCTAssertEqual(controller.state().reader?.progress, 0.5)
        XCTAssertEqual(reader.word.offset, 0, "no jump while dragging")
        controller.perform(.scrub(0.5, commit: true))
        XCTAssertNil(controller.local.scrubbing)
        XCTAssertGreaterThan(reader.word.offset, 0)
    }

    func testFollowingTheWordContentsCreditsAndTheNotice() async throws {
        let reader = try await open()
        controller.perform(.stopFollowing)
        XCTAssertFalse(reader.followsWord)
        XCTAssertEqual(controller.state().reader?.follows, false)
        controller.perform(.backToWord)
        XCTAssertTrue(reader.followsWord)

        controller.perform(.toggleContents)
        XCTAssertTrue(controller.local.contentsOpen)
        XCTAssertEqual(controller.state().reader?.contents.open, true)
        XCTAssertTrue(controller.overlayOpen)
        controller.perform(.dismiss)
        XCTAssertFalse(controller.local.contentsOpen)

        controller.perform(.credits)
        XCTAssertEqual(controller.state().credits, Credits.text)
        controller.perform(.dismiss)
        XCTAssertNil(controller.state().credits)

        reader.message = "Something"
        XCTAssertEqual(controller.state().reader?.notice, "Something")
        controller.perform(.dismissNotice)
        XCTAssertNil(reader.message)
        XCTAssertGreaterThan(recorder.changes, 0, "the window's own state changes ask for a new state")
    }

    func testPlayAndPauseWithoutTheVoice() async throws {
        settings.voiceOn = false
        let reader = try await open()
        controller.perform(.togglePlay)
        XCTAssertTrue(reader.isPlaying)
        XCTAssertEqual(controller.state().reader?.playing, true)
        controller.perform(.togglePlay)
        XCTAssertFalse(reader.isPlaying)
    }

    func testSettingsCommands() async throws {
        settings.voiceOn = true
        controller.perform(.toggleVoice)
        XCTAssertFalse(settings.voiceOn)
        controller.perform(.setPace(300))
        XCTAssertEqual(settings.pace, 300)
        controller.perform(.setRate(1.25))
        XCTAssertEqual(settings.rate, 1.25)
        controller.perform(.look(.word))
        XCTAssertEqual(settings.look, .word)
        controller.perform(.setTextSize(19))
        controller.perform(.textStep(1))
        XCTAssertEqual(settings.textSize, 21)
        controller.perform(.textStep(-1))
        controller.perform(.textStep(-1))
        XCTAssertEqual(settings.textSize, 17)
        controller.perform(.setTextSize(32))
        controller.perform(.textStep(1))
        XCTAssertEqual(settings.textSize, 32, "no bigger than the largest size")
        controller.perform(.pickVoice(WindowCommand.macVoice))
        XCTAssertTrue(settings.systemVoice)
    }

    func testPanelsAndDeletingAskThePresenter() async throws {
        controller.perform(.openFile)
        XCTAssertEqual(recorder.opened, 1)
        controller.perform(.confirmDelete(UUID()))
        XCTAssertTrue(recorder.deleting.isEmpty, "no such text: nothing to delete")
        let reader = try await open()
        controller.perform(.confirmDelete(reader.item.id))
        XCTAssertEqual(recorder.deleting.map(\.id), [reader.item.id])
        XCTAssertNotNil(books.library.item(reader.item.id), "deleting waits for the sheet")
    }

    // MARK: The page's parts

    func testNotesAndPicturesOfThePage() async throws {
        let body = "One line with a note.\nA caption."
        var imported = try Importer.paste(body)
        imported.details.structure = Structure(
            blocks: [Block(at: 22, kind: .caption)],
            figures: [Figure(at: 22, asset: "dot.png", width: 1, height: 1), Figure(at: 22, asset: "photo.png", width: 40, height: 30, caption: 22)],
            notes: [Note(at: 21, label: "1", text: "What the note says.")])
        func png(_ width: Int, _ height: Int) throws -> Data {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                       isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            return try XCTUnwrap(rep?.representation(using: .png, properties: [:]))
        }
        imported.assets = ["dot.png": try png(1, 1), "photo.png": try png(40, 30)]
        controller.perform(.select(try await books.library.add(imported).id))
        let reader = try XCTUnwrap(books.reader)
        XCTAssertNil(controller.pageStructure(), "not loaded yet")
        await reader.open()
        let page = try XCTUnwrap(controller.pageStructure())
        XCTAssertEqual(page.figures.map(\.path), [reader.figureFile(page.pictures[0]).path], "a spacer of one pixel is no picture")
        controller.perform(.note(0, CGPoint(x: 3, y: 4)))
        controller.perform(.note(1, .zero))
        XCTAssertEqual(recorder.notes.map(\.0.text), ["What the note says."])
        XCTAssertEqual(recorder.notes.first?.1, CGPoint(x: 3, y: 4))
        controller.perform(.figure(0))
        controller.perform(.figure(-1))
        XCTAssertEqual(recorder.pictures.map(\.1), ["A caption."])
        XCTAssertEqual(recorder.pictures.first?.0.lastPathComponent, "photo.png")
        controller.perform(.figureShown(0))
        XCTAssertTrue(recorder.ready.isEmpty, "only a picture of a PDF is cut")
        controller.perform(.figureFailed(0))
        XCTAssertFalse(controller.state().reader?.missingImages ?? true, "only an article can fetch its pictures again")
    }

    // MARK: The library's page

    func testTheSectionsAndTheStats() async throws {
        XCTAssertNil(controller.state().home, "nothing in the library: the empty state")
        settings.section = .books
        let item = try await books.library.add(Importer.paste(text))
        XCTAssertEqual(controller.state().home?.section, "books")
        XCTAssertEqual(controller.state().home?.counts, ["Reading 0", "Up next 1", "Finished 0"])
        controller.perform(.section(.articles))
        XCTAssertEqual(settings.section, .articles)
        XCTAssertEqual(controller.state().home?.empty, "Share a web article, or paste its link.")
        controller.perform(.section(.stats))
        XCTAssertNotNil(controller.state().home?.stats?.empty)
        books.library.setPosition(20, of: item.id, units: 20, seconds: 600)
        let stats = try XCTUnwrap(controller.state().home?.stats)
        XCTAssertNil(stats.empty)
        XCTAssertEqual(stats.minutes, "10")
        XCTAssertEqual(stats.heat.count, 26 * 7)
        XCTAssertEqual(stats.heat[stats.today], Spent(units: 20, seconds: 600).heat)
        XCTAssertEqual(stats.heat.suffix(from: stats.today + 1).filter { $0 != 5 }.count, 0, "the days to come")
        XCTAssertEqual(stats.texts.map(\.label), [item.title])
        XCTAssertFalse(stats.canForward || stats.canBack)

        controller.perform(.statsDay(stats.today))
        XCTAssertEqual(controller.state().home?.stats?.picked, stats.today)
        XCTAssertTrue(controller.state().home?.stats?.dayLine.contains("10 min") ?? false)
        controller.perform(.statsDay(stats.today))
        XCTAssertEqual(controller.state().home?.stats?.dayLine, "Click a day")
        controller.perform(.statsDay(26 * 7 + 3))
        XCTAssertNil(controller.local.statsDay, "a day to come")

        let current = try XCTUnwrap(stats.bars.firstIndex(where: \.current))
        controller.perform(.statsBar(current))
        XCTAssertTrue(controller.state().home?.stats?.line.contains("10 min") ?? false)
        controller.perform(.statsPeriod(.year))
        XCTAssertNil(controller.local.statsBar)
        XCTAssertEqual(controller.state().home?.stats?.bars.count, Day(Date()).month)
        controller.perform(.statsStep(-1))
        XCTAssertEqual(controller.state().home?.stats?.canForward, true)
        XCTAssertEqual(controller.state().home?.stats?.textsEmpty, "Nothing read in this range.")
        controller.perform(.statsStep(1))
        controller.perform(.statsStep(1))
        XCTAssertEqual(controller.local.statsOffset, 0, "never past today")

        books.library.delete(item.id)
        XCTAssertEqual(controller.state().home?.stats?.texts.map(\.label), ["Deleted texts"])
    }

    func testAPastedLinkShowsAmongTheArticlesAndTheFiltersPick() async throws {
        let links = folder.appendingPathComponent("Links", isDirectory: true)
        books.inbox = { try ArticleInbox(folder: links) }
        books.fetch = { _ in throw ImportError.empty }
        settings.section = .books
        _ = try await open()
        books.addText("https://www.example.com/a")
        XCTAssertNil(books.reader, "the link shows while it becomes an article")
        controller.react()
        while books.isFetching { await Task.yield() }
        var home = try XCTUnwrap(controller.state().home)
        XCTAssertEqual(home.section, "articles")
        XCTAssertEqual(home.queue.map(\.host), ["www.example.com"])
        XCTAssertEqual(home.queue.map(\.failed), [true])
        controller.perform(.section(.books))
        XCTAssertEqual(controller.state().home?.queueLine, "1 import failed · Show")

        books.fetch = { url in
            var details = Details()
            details.source = url
            return ImportedText(title: "The article", body: "A first line.\nAnd a second one.", details: details)
        }
        let id = try XCTUnwrap(books.pending.first?.id)
        controller.perform(WindowCommand.event(PR_EVENT_ARTICLE_RETRY, 0, 0, id.uuidString)!)
        while books.isFetching { await Task.yield() }
        controller.perform(.select(nil))
        controller.perform(.section(.articles))
        let row = try XCTUnwrap(controller.state().items.first(where: \.article))
        XCTAssertEqual(row.publisher, "example.com")
        XCTAssertEqual(row.number, "№ 01")
        XCTAssertTrue(row.line?.hasPrefix("Unread · ") ?? false)
        controller.perform(.filter(.finished))
        home = try XCTUnwrap(controller.state().home)
        XCTAssertEqual(home.empty, "Nothing here yet.")
        XCTAssertEqual(controller.state().items.first(where: \.article)?.shown, false)
        controller.perform(.filter(.unread))
        XCTAssertNil(controller.state().home?.empty)
    }

    // MARK: Menus

    func testTheSpeedMenuHasTheRatesWithTheVoiceAndThePacesWithout() {
        settings.voiceOn = true
        settings.rate = 1.5
        let rates = controller.menu(PR_MENU_SPEED, id: nil) ?? []
        XCTAssertEqual(rates.map(\.title), ReadingSettings.rates.map(WindowState.times))
        XCTAssertEqual(rates.filter(\.checked).map(\.command), [.setRate(1.5)])
        settings.voiceOn = false
        settings.pace = 250
        let paces = controller.menu(PR_MENU_SPEED, id: nil) ?? []
        XCTAssertEqual(paces.first?.title, "150 words a minute")
        XCTAssertEqual(paces.count, ReadingSettings.paces.count)
        XCTAssertEqual(paces.filter(\.checked).map(\.title), ["250 words a minute"])
    }

    func testTheShowMenu() {
        settings.look = .page
        let items = controller.menu(PR_MENU_SHOW, id: nil) ?? []
        XCTAssertEqual(items.map(\.title), ["Page", "One Word", "Cover"])
        XCTAssertEqual(items.map(\.checked), [true, false, false])
        XCTAssertEqual(items.map(\.key), ["1", "2", "3"])
        XCTAssertEqual(items.map(\.command), [.look(.page), .look(.word), .look(.cover)])
    }

    func testTheOptionsMenu() throws {
        settings.systemVoice = true
        settings.textSize = 21
        let items = try XCTUnwrap(controller.menu(PR_MENU_OPTIONS, id: nil))
        XCTAssertEqual(items.map(\.title), ["Voice", "-", "Page Colour", "Font", "Text Size", "Line Spacing", "Margins", "-", "Credits…"])
        let voices = try XCTUnwrap(items[0].submenu)
        let app = AppState.shared
        XCTAssertEqual(voices.count, app.voices.voices.count + 4)
        let blue = try XCTUnwrap(voices[voices.count - 3].submenu)
        XCTAssertEqual(voices[voices.count - 3].title, app.blue.menuTitle)
        XCTAssertEqual(blue.map(\.command), Blue.voices.map { .pickVoice($0) })
        XCTAssertEqual(blue.first?.title, "Michael")
        XCTAssertEqual(voices.first?.title, app.voices.voices.first.map { "\($0.name) · \(app.voices.availability(of: $0).label)" })
        XCTAssertEqual(voices.last, MenuEntry(title: "Mac Voice", checked: true, command: .pickVoice(WindowCommand.macVoice)))
        XCTAssertEqual(voices.filter(\.checked).count, 1)
        let sizes = try XCTUnwrap(items[4].submenu)
        XCTAssertEqual(sizes.map(\.title), ReadingSettings.sizes.map { "\(Int($0)) pt" })
        XCTAssertEqual(sizes.filter(\.checked).map(\.title), ["21 pt"])
        XCTAssertEqual(items[8].command, .credits)
        // Each choice of the page is in its submenu, and picking it checks it.
        for (command, row, title) in [(WindowCommand.theme(.paper), 2, "Paper"), (.font(.charter), 3, "Charter"), (.spacing(.loose), 5, "Loose"), (.margins(.wide), 6, "Wide")] {
            controller.perform(command)
            let menu = try XCTUnwrap(controller.menu(PR_MENU_OPTIONS, id: nil)?[row].submenu)
            XCTAssertEqual(menu.filter(\.checked).map(\.title), [title])
            XCTAssertEqual(menu.filter(\.checked).map(\.command), [command])
        }
    }

    func testTheRowAndChapterMenus() async throws {
        XCTAssertNil(controller.menu(PR_MENU_ROW, id: UUID().uuidString), "an unknown row has no menu")
        let reader = try await open()
        XCTAssertEqual(controller.menu(PR_MENU_ROW, id: reader.item.id.uuidString), [MenuEntry(title: "Delete…", command: .confirmDelete(reader.item.id))])
        XCTAssertNil(controller.menu(PR_MENU_BACK, id: nil), "no chapter before the first")
        XCTAssertEqual(controller.menu(PR_MENU_FORWARD, id: nil), [MenuEntry(title: "Next Chapter: Chapter Two", command: .jump(reader.chapters[1].start))])
        controller.perform(.nextChapter)
        controller.perform(.forward)
        XCTAssertEqual(controller.menu(PR_MENU_BACK, id: nil)?.first?.title, "Previous Chapter: Chapter Two", "first to the start of this chapter")
        XCTAssertNil(controller.menu(PR_MENU_FORWARD, id: nil))

        controller.perform(.menu(PR_MENU_ROW, CGPoint(x: 10, y: 20), reader.item.id.uuidString))
        XCTAssertEqual(recorder.menus.count, 1)
        XCTAssertEqual(recorder.menus.first?.1, CGPoint(x: 10, y: 20))
        controller.perform(.menu(PR_MENU_FORWARD, .zero, nil))
        XCTAssertEqual(recorder.menus.count, 1, "no menu without items")
    }

    func testTheNativeMenuCarriesTitlesChecksAndCommands() throws {
        var picked: [WindowCommand] = []
        let entries = [MenuEntry(title: "Page", checked: true, symbol: "text.alignleft", key: "1", command: .look(.page)), .separator,
                       MenuEntry(title: "Text Size", submenu: [MenuEntry(title: "19 pt", command: .setTextSize(19))])]
        let menu = MenuEntry.menu(entries) { picked.append($0) }
        XCTAssertEqual(menu.items.map(\.title), ["Page", "", "Text Size"])
        XCTAssertEqual(menu.items[0].state, .on)
        XCTAssertEqual(menu.items[0].keyEquivalent, "1")
        XCTAssertNotNil(menu.items[0].image)
        XCTAssertTrue(menu.items[1].isSeparatorItem)
        let size = try XCTUnwrap(menu.items[2].submenu?.items.first)
        XCTAssertEqual(size.title, "19 pt")
        XCTAssertEqual(size.state, .off)
        // What AppKit does when the item is picked (performActionForItem needs a running NSApplication).
        for item in [menu.items[0], size] { _ = (item.target as AnyObject?)?.perform(item.action, with: item) }
        XCTAssertEqual(picked, [.look(.page), .setTextSize(19)])
    }

    func testDroppingTextAndFiles() async throws {
        let board = NSPasteboard(name: .init("pocketreader.test.\(UUID())"))
        board.clearContents()
        board.setString("A dropped text. It has two sentences.", forType: .string)
        XCTAssertTrue(WindowView.canRead(board))
        XCTAssertTrue(WindowView.drop(board, into: books))
        for _ in 0..<50 where books.library.items.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(books.library.items.first?.title, "A dropped text. It has two sentences.")
        board.clearContents()
        XCTAssertFalse(WindowView.canRead(board))
        XCTAssertFalse(WindowView.drop(board, into: books))
        board.releaseGlobally()
    }

    /// The sidebar toggle flips the setting, keeps it in UserDefaults and sends it in the state.
    func testToggleSidebarFlipsAndKeepsTheSetting() {
        settings.sidebarShown = true
        controller.perform(.toggleSidebar)
        XCTAssertFalse(settings.sidebarShown)
        XCTAssertEqual(UserDefaults.standard.object(forKey: "sidebarShown") as? Bool, false)
        XCTAssertFalse(controller.state().sidebarShown)
        controller.perform(.toggleSidebar)
        XCTAssertTrue(controller.state().sidebarShown)
    }

    /// While a native menu runs its own loop, the reader's chrome is held up, and let go after.
    func testChromeHeldWhileAMenuIsOpen() {
        XCTAssertFalse(controller.state().chromeHeld)
        var during: Bool?
        controller.holdingChrome { during = controller.state().chromeHeld }
        XCTAssertEqual(during, true)
        XCTAssertFalse(controller.state().chromeHeld)
        controller.setWindowHeld(true)
        XCTAssertTrue(controller.state().chromeHeld, "a sheet, or the window is not key")
        controller.setWindowHeld(false)
        XCTAssertFalse(controller.state().chromeHeld)
    }
}
