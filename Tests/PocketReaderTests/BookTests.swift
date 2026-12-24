import Foundation
import ReaderCore
import XCTest
@testable import PocketReader

final class BookTests: XCTestCase {
    private func tone(_ seconds: Double) -> [Float] {
        (0..<Int(seconds * 24_000)).map { Float(sin(Double($0) * 2 * .pi * 220 / 24_000)) * 0.5 }
    }

    func testSilencesFindTheGapBetweenWords() {
        let audio = tone(0.5) + [Float](repeating: 0, count: 7_200) + tone(0.5)
        let found = Silences.find(audio)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].start, 0.5, accuracy: 0.02)
        XCTAssertEqual(found[0].end, 0.8, accuracy: 0.02)
    }

    func testSilencesIgnoreShortDipsAndShortAudio() {
        XCTAssertEqual(Silences.find(tone(0.5) + [Float](repeating: 0, count: 1_200) + tone(0.5)), [])
        XCTAssertEqual(Silences.find([0, 0, 0]), [])
    }

    @MainActor func testLibraryKeepsThePlaceOfATextAddedAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library(folder: folder)
        let first = try await library.add(Importer.paste("A first line.\nAnd a second one."))
        library.setPosition(14, of: first.id, units: 14, seconds: 3)
        let again = try await library.add(Importer.paste("A first line.\nAnd a second one."))
        XCTAssertEqual(again.id, first.id)
        XCTAssertEqual(Library(folder: folder).position(of: first.id), 14)
        XCTAssertEqual(library.items.count, 1)
    }

    func testPasteTitleIsTheFirstWords() throws {
        let long = String(repeating: "word ", count: 30) + "\nrest"
        XCTAssertEqual(try Importer.paste("Short title\nbody").title, "Short title")
        XCTAssertTrue(try Importer.paste(long).title.hasSuffix("…"))
        XCTAssertThrowsError(try Importer.paste("  \n — "))
    }
}
