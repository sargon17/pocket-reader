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
        func openFile() { opened += 1 }
        func confirmDelete(_ item: PocketReader.LibraryItem) { deleting.append(item) }
        func showMenu(_ entries: [MenuEntry], at point: CGPoint) { menus.append((entries, point)) }
        func changed() { changes += 1 }
    }

    private var folder: URL!
    private var books: Books!
    private var controller: WindowController!
    private var recorder: Recorder!
    private var saved: (voiceOn: Bool, look: Look, pace: Double, textSize: Double, systemVoice: Bool, rate: Float, sidebarShown: Bool)!
    private let settings = ReadingSettings.shared
    private let text = "Chapter One\nIt was a fine day. The sun shone on the hills.\nChapter Two\nIt rained all night. Then it stopped."

    override func setUp() async throws {
        saved = (settings.voiceOn, settings.look, settings.pace, settings.textSize, settings.systemVoice, settings.rate, settings.sidebarShown)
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
                                          "pageLabel", "timeLeft", "speed", "word", "before", "letter", "after", "hasPreviousChapter", "hasNextChapter",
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
        XCTAssertEqual(items.map(\.title), ["Voice", "Text Size", "-", "Credits…"])
        let voices = try XCTUnwrap(items[0].submenu)
        let app = AppState.shared
        XCTAssertEqual(voices.count, app.voices.voices.count + 2)
        XCTAssertEqual(voices.first?.title, app.voices.voices.first.map { "\($0.name) · \(app.voices.availability(of: $0).label)" })
        XCTAssertEqual(voices.last, MenuEntry(title: "Mac Voice", checked: true, command: .pickVoice(WindowCommand.macVoice)))
        XCTAssertEqual(voices.filter(\.checked).count, 1)
        let sizes = try XCTUnwrap(items[1].submenu)
        XCTAssertEqual(sizes.map(\.title), ReadingSettings.sizes.map { "\(Int($0)) pt" })
        XCTAssertEqual(sizes.filter(\.checked).map(\.title), ["21 pt"])
        XCTAssertEqual(items[3].command, .credits)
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
