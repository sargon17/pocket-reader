import AppKit
import PocketReaderUI
import XCTest
@testable import PocketReader

/// window events and keys become the right commands (ui/CONTRACT.md, ReaderView.shortcuts, LibraryView).
final class WindowCommandTests: XCTestCase {
    func testEveryWindowEventHasItsCommand() {
        let id = UUID()
        func event(_ kind: UInt32, _ a: Int64 = 0, _ b: Int64 = 0, text: String? = nil) -> WindowCommand? { WindowCommand.event(kind, a, b, text) }
        XCTAssertEqual(event(PR_EVENT_WORD_CLICKED, 1234), .jump(1234))
        XCTAssertEqual(event(PR_EVENT_SELECT, text: id.uuidString), .select(id))
        XCTAssertNil(event(PR_EVENT_SELECT), "no id: a broken event, not \"select nothing\"")
        XCTAssertNil(event(PR_EVENT_SELECT, text: "not a uuid"))
        XCTAssertEqual(event(PR_EVENT_HOME), .select(nil), "the Home row clears the selection")
        XCTAssertEqual(event(PR_EVENT_PLAY_ITEM, text: id.uuidString), .playItem(id))
        XCTAssertNil(event(PR_EVENT_PLAY_ITEM), "Play needs the text's id")
        XCTAssertEqual(event(PR_EVENT_PASTE), .paste)
        XCTAssertEqual(event(PR_EVENT_OPEN_FILE), .openFile)
        XCTAssertEqual(event(PR_EVENT_TOGGLE_PLAY), .togglePlay)
        XCTAssertEqual(event(PR_EVENT_BACK), .back)
        XCTAssertEqual(event(PR_EVENT_FORWARD), .forward)
        XCTAssertEqual(event(PR_EVENT_VOICE), .toggleVoice)
        XCTAssertEqual(event(PR_EVENT_SCRUB, 250_000, 0), .scrub(0.25, commit: false))
        XCTAssertEqual(event(PR_EVENT_SCRUB, 1_000_000, 1), .scrub(1, commit: true))
        XCTAssertEqual(event(PR_EVENT_SCRUB, 2_000_000, 1), .scrub(1, commit: true), "kept inside the text")
        XCTAssertEqual(event(PR_EVENT_SCROLLED), .stopFollowing)
        XCTAssertEqual(event(PR_EVENT_BACK_TO_WORD), .backToWord)
        XCTAssertEqual(event(PR_EVENT_CONTENTS), .toggleContents)
        XCTAssertEqual(event(PR_EVENT_CHAPTER, 3), .chapter(3))
        XCTAssertEqual(event(PR_EVENT_DISMISS), .dismiss)
        XCTAssertEqual(event(PR_EVENT_DISMISS_NOTICE), .dismissNotice)
        XCTAssertEqual(event(PR_EVENT_TOGGLE_SIDEBAR), .toggleSidebar)
        XCTAssertEqual(event(PR_EVENT_NOTE, 2, (Int64(612) << 32) | 431), .note(2, CGPoint(x: 612, y: 431)))
        XCTAssertEqual(event(PR_EVENT_FIGURE, 1), .figure(1))
        XCTAssertEqual(event(PR_EVENT_FIGURE_SHOWN, 1), .figureShown(1))
        XCTAssertEqual(event(PR_EVENT_FIGURE_FAILED, 1), .figureFailed(1))
        XCTAssertEqual(event(PR_EVENT_RETRY_IMAGES), .retryImages)
        XCTAssertEqual((0..<3).map { event(PR_EVENT_SECTION, $0) }, [.section(.books), .section(.articles), .section(.stats)])
        XCTAssertNil(event(PR_EVENT_SECTION, 3))
        XCTAssertEqual(event(PR_EVENT_FILTER, 2), .filter(.reading))
        XCTAssertNil(event(PR_EVENT_FILTER, -1))
        XCTAssertEqual(event(PR_EVENT_ARTICLE_RETRY, text: id.uuidString), .retryArticle(id))
        XCTAssertEqual(event(PR_EVENT_ARTICLE_REMOVE, text: id.uuidString), .removeArticle(id))
        XCTAssertEqual(event(PR_EVENT_STATS_DAY, 17), .statsDay(17))
        XCTAssertEqual(event(PR_EVENT_STATS_PERIOD, 1), .statsPeriod(.month))
        XCTAssertEqual(event(PR_EVENT_STATS_STEP, -1), .statsStep(-1))
        XCTAssertEqual(event(PR_EVENT_STATS_BAR, 4), .statsBar(4))
        XCTAssertNil(event(99))
    }

    func testTheMenuEventUnpacksItsPoint() {
        let packed = (Int64(612) << 32) | (Int64(431) & 0xffff_ffff)
        XCTAssertEqual(WindowCommand.event(PR_EVENT_MENU, Int64(PR_MENU_SPEED), packed, nil), .menu(PR_MENU_SPEED, CGPoint(x: 612, y: 431), nil))
        let negative = (Int64(-4) << 32) | (Int64(-7) & 0xffff_ffff)
        XCTAssertEqual(WindowCommand.event(PR_EVENT_MENU, Int64(PR_MENU_ROW), negative, "id"), .menu(PR_MENU_ROW, CGPoint(x: -4, y: -7), "id"))
    }

    func testTheKeys() {
        let selected = UUID()
        func key(_ code: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = [], overlay: Bool = false, selection: UUID? = selected) -> WindowCommand? {
            WindowCommand.key(code: code, characters: chars, modifiers: flags, overlayOpen: overlay, selection: selection)
        }
        XCTAssertEqual(key(49, " "), .togglePlay)
        XCTAssertEqual(key(123, "\u{F702}", [.numericPad, .function]), .back, "arrows carry the numeric pad and function flags")
        XCTAssertEqual(key(124, "\u{F703}", [.numericPad, .function]), .forward)
        XCTAssertEqual(key(46, "m"), .toggleVoice)
        XCTAssertEqual(key(46, "M", .capsLock), .toggleVoice)
        XCTAssertEqual(key(51, "\u{7F}"), .confirmDelete(selected))
        XCTAssertEqual(key(117, "\u{F728}", .function), .confirmDelete(selected))
        XCTAssertNil(key(51, "\u{7F}", selection: nil), "nothing selected: nothing to delete")
        XCTAssertEqual(key(53, "\u{1B}", overlay: true), .dismiss)
        XCTAssertNil(key(53, "\u{1B}"), "Esc goes to Blood when nothing is open")
        XCTAssertEqual(key(33, "[", .command), .previousChapter)
        XCTAssertEqual(key(30, "]", .command), .nextChapter)
        XCTAssertEqual(key(24, "=", .command), .textStep(1))
        XCTAssertEqual(key(24, "+", [.command, .shift]), .textStep(1))
        XCTAssertEqual(key(27, "-", .command), .textStep(-1))
        XCTAssertEqual(key(18, "1", .command), .look(.page))
        XCTAssertEqual(key(19, "2", .command), .look(.word))
        XCTAssertEqual(key(20, "3", .command), .look(.cover))
        XCTAssertEqual(key(17, "t", .command), .toggleContents)
        XCTAssertEqual(key(9, "v", .command), .paste)
        XCTAssertEqual(key(31, "o", .command), .openFile)
        XCTAssertNil(key(49, " ", .option), "modified keys are not the shortcuts")
        XCTAssertNil(key(46, "m", .shift))
        XCTAssertNil(key(9, "v", [.command, .option]))
        XCTAssertNil(key(12, "q", .command), "⌘Q stays the app's")
        XCTAssertNil(key(0, "a"), "other keys go to Blood")
        XCTAssertEqual(key(1, "s", [.command, .control]), .toggleSidebar, "⌃⌘S, as in other Mac apps")
        XCTAssertEqual(key(1, "S", [.command, .control, .capsLock]), .toggleSidebar)
        XCTAssertNil(key(1, "s", .command), "⌘S alone is not the sidebar")
        XCTAssertNil(key(1, "s", [.command, .control, .shift]))
        XCTAssertNil(key(17, "t", [.command, .control]), "⌃⌘ with another key is nothing")
    }
}
