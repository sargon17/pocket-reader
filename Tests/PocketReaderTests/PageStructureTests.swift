import Foundation
import ReaderCore
import XCTest
@testable import PocketReader

/// The parts of a text, as Blood takes them: counted in paragraphs.
final class PageStructureTests: XCTestCase {
    private func page(_ lines: [String], _ make: (_ start: [Int]) -> Structure) -> PageStructure {
        let book = Book(lines.joined(separator: "\n"))
        return PageStructure(book: book, structure: make(book.paragraphs.map(\.start)), file: { URL(fileURLWithPath: "/pictures/" + $0.asset) })
    }

    func testBlocksEmphasisNotesAndPictures() throws {
        var cut = Figure(at: 0, asset: "z.jpg")
        cut.region = PageBox(page: 1, x: 0, y: 0, width: 9, height: 9)
        let made = page(["Title", "Some bold words", "A point", "More of it", "Third"]) { start in
            cut.at = start[4] + 5
            return Structure(blocks: [Block(at: start[0], kind: .heading, level: 6), Block(at: start[2], kind: .listItem, level: 5),
                               Block(at: start[3], kind: .listItem, level: 1, continued: true), Block(at: start[4], kind: .listItem, level: 1, number: 3, quote: 1)],
                      runs: [Run(at: start[1] + 5, length: 4, style: [.bold, .italic])],
                      figures: [Figure(at: start[1], asset: "a.png", width: 400, height: 300),
                                cut],
                      notes: [Note(at: start[2], label: "1", text: "At the end of the second line."), Note(at: start[4] + 5, label: "2", text: "At the end.")])
        }
        XCTAssertEqual(made.blocks.map(\.row), [0, 2, 3, 4])
        XCTAssertEqual(made.blocks.map(\.level), [4, 3, 1, 1], "as deep as the page draws them")
        XCTAssertEqual(made.blocks.map(\.marker), [nil, "•", nil, "3."])
        XCTAssertEqual(made.runs, [.init(row: 1, at: 5, len: 4, style: 3)])
        XCTAssertEqual(made.notes.map(\.row), [1, 4])
        XCTAssertEqual(made.notes.map(\.at), [15, 5], "after the last character of the paragraph")
        XCTAssertEqual(made.figures.map(\.row), [1, 5], "one after the last paragraph")
        XCTAssertEqual(made.figures.map(\.ready), [true, false], "a picture of a PDF is cut when it shows")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(made)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["blocks", "runs", "notes", "figures"])
    }

    func testOnlyProgramTextIsMonospaced() {
        let made = page(["let x = [1, 2];", "print(x);", "Prose.", "The curfew tolls the knell", "of parting day"]) { start in
            Structure(blocks: [0, 1, 3, 4].map { Block(at: start[$0], kind: .code) })
        }
        XCTAssertEqual(made.blocks.map(\.role), ["mono", "mono", "code", "code"])
    }
}
