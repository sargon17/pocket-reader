import Foundation
import ReaderCore
import XCTest
@testable import PocketReader

/// The drawn window's state (ui/CONTRACT.md): its keys, and labels as the SwiftUI views wrote them.
@MainActor
final class WindowStateTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func object(_ state: WindowState) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(state.json())) as? [String: Any])
    }

    /// In the user's locale, as SwiftUI showed it: "1,5×" in Italy.
    func testSpeedIsTimesWithTheVoiceAndWordsAMinuteWithout() {
        func speed(_ rate: Float) -> String {
            WindowState.speed(voiceOn: true, rate: rate, pace: 250).replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
        }
        XCTAssertEqual(speed(1.5), "1.5×")
        XCTAssertEqual(speed(1), "1×")
        XCTAssertEqual(speed(1.25), "1.25×")
        XCTAssertEqual(WindowState.speed(voiceOn: false, rate: 1.5, pace: 250), "250 wpm")
    }

    func testAnEmptyLibrarySaysNothingToReadYet() async throws {
        let library = Library(folder: folder)
        let state = WindowState.make(library: library, selection: nil, reader: nil, importing: false, settings: .shared,
                                     view: WindowViewState(), credits: "Credits")
        let json = try object(state)
        XCTAssertEqual((json["items"] as? [Any])?.count, 0)
        XCTAssertEqual(json["importing"] as? Bool, false)
        XCTAssertEqual(json["dropTarget"] as? Bool, false)
        XCTAssertNil(json["reader"], "no reader: the key is left out, which Blood reads as null")
        XCTAssertNil(json["credits"])
        XCTAssertEqual(json["sidebarShown"] as? Bool, ReadingSettings.shared.sidebarShown)
        XCTAssertEqual(json["chromeHeld"] as? Bool, false)
        let empty = try XCTUnwrap(json["empty"] as? [String: String])
        XCTAssertEqual(empty["title"], "Nothing to read yet")
        XCTAssertEqual(empty["body"], WindowState.emptyBody)
    }

    func testItemsCarryTheRowLabelsAndTheSelection() async throws {
        let library = Library(folder: folder)
        let item = try await library.add(Importer.paste("A first line.\nAnd a second one, a bit longer than the first."))
        library.setPosition(item.length / 2, of: item.id)
        var view = WindowViewState()
        view.dropTarget = true
        view.creditsOpen = true
        let state = WindowState.make(library: library, selection: item.id, reader: nil, importing: true, settings: .shared,
                                     view: view, credits: "Credits")
        let json = try object(state)
        let items = try XCTUnwrap(json["items"] as? [[String: Any]])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0]["id"] as? String, item.id.uuidString)
        XCTAssertEqual(items[0]["title"] as? String, item.title)
        XCTAssertNil(items[0]["cover"], "a pasted text has no cover file")
        let detail = try XCTUnwrap(items[0]["detail"] as? String)
        XCTAssertTrue(detail.hasPrefix("50% · ") && detail.hasSuffix(" left"), detail)
        XCTAssertEqual(items[0]["progress"] as? Double, 0.5, "the home view's Continue card reads it")
        XCTAssertEqual(json["selection"] as? String, item.id.uuidString)
        XCTAssertEqual(json["importing"] as? Bool, true)
        XCTAssertEqual(json["dropTarget"] as? Bool, true)
        XCTAssertEqual(json["credits"] as? String, "Credits")
        XCTAssertEqual((json["empty"] as? [String: String])?["title"], "Pick a text")
    }

    func testTheRowDetailIsFinishedAtTheEndAndOnlyTheTimeBeforeTheStart() async throws {
        var item = LibraryItem(title: "T", length: 5400)
        XCTAssertFalse(WindowState.detail(item, settings: .shared).contains("%"))
        item.position = 5400
        XCTAssertEqual(WindowState.detail(item, settings: .shared), "Finished")
    }

    /// A menu, a sheet or a window that is not key holds the reader's chrome (focus while listening).
    func testChromeHeldFollowsTheMenuAndTheWindow() async throws {
        let library = Library(folder: folder)
        func held(_ view: WindowViewState) throws -> Bool? {
            try object(WindowState.make(library: library, selection: nil, reader: nil, importing: false, settings: .shared,
                                        view: view, credits: "")) ["chromeHeld"] as? Bool
        }
        var view = WindowViewState()
        XCTAssertEqual(try held(view), false)
        view.menuOpen = true
        XCTAssertEqual(try held(view), true)
        view.menuOpen = false
        view.windowHeld = true
        XCTAssertEqual(try held(view), true)
    }
}
