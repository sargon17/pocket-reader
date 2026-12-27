import XCTest
@testable import PocketReader

final class RecognizedTimingTests: XCTestCase {
    private func times(_ text: String, _ words: [String]) throws -> [Double] {
        let tokens = WordTimeline.tokens(text)
        let heard = words.enumerated().map { index, text in
            RecognizedWord(text: text, start: Double(index), end: Double(index) + 0.5)
        }
        let spans = try XCTUnwrap(RecognizedWord.spans(tokens, words: heard, duration: 5))
        return WordTimeline.starts(tokens, spans: spans, duration: 5)
    }

    func testNumericAnchorsUseRecognizedStarts() throws {
        XCTAssertEqual(try times("At 7:45, pay $49.95.", ["at", "7:45", "pay", "49.95"]), [0, 1, 2, 3])
    }

    func testInsertionAndSubstitutionKeepLaterWordsInSync() throws {
        XCTAssertEqual(try times("Check the README now.", ["check", "uh", "the", "rhidmi", "now"]), [0, 2, 2.5, 4])
    }

    func testSpelledOutTimeKeepsSourceAndNextAnchor() throws {
        XCTAssertEqual(try times("At 7:45 today", ["at", "seven", "forty", "five", "today"]), [0, 0.5, 4])
    }

    func testRepeatedWordAndMissingWord() throws {
        XCTAssertEqual(try times("Very very quiet here", ["very", "very", "here"]), [0, 1, 1.5, 2])
    }

    func testPoorMatchAndInvalidRangesUseEstimatedTiming() {
        let tokens = WordTimeline.tokens("One two three")
        for words: [RecognizedWord] in [[], [.init(text: "two", start: 1, end: 2)],
                                        [.init(text: "one", start: -1, end: 0), .init(text: "two", start: 3, end: 2)]] {
            XCTAssertNil(RecognizedWord.spans(tokens, words: words, duration: 3))
        }
    }
}
