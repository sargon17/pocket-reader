import XCTest
@testable import PocketReader

final class WordTimelineTests: XCTestCase {
    private func texts(_ s: String) -> [String] { WordTimeline.tokens(s).map(\.text) }

    func testTokensKeepPunctuationAndOffsets() {
        let t = WordTimeline.tokens("Hello, big world.")
        XCTAssertEqual(t.map(\.text), ["Hello,", "big", "world."])
        XCTAssertEqual(t.map(\.offset), [0, 7, 11])
    }

    func testTokensSplitDashesAndLongCompounds() {
        XCTAssertEqual(texts("Well—it’s a state-of-the-art e-mail"), ["Well—", "it’s", "a", "state-", "of-the-", "art", "e-mail"])
    }

    func testSymbolsJoinTheWordBefore() {
        XCTAssertEqual(texts("one — two • three"), ["one —", "two •", "three"])
    }

    func testSpokenFormIsLatinLettersOnly() {
        let spoken = WordTimeline.tokens("It’s café, 2026 Москва (v2.0)").map(\.spoken)
        XCTAssertEqual(spoken, ["it's", "cafe", "", "", "v"])
    }

    func testStartsUseAlignedTimesAndFillGaps() {
        let t = WordTimeline.tokens("In 2026 it cost $1,250 99")
        let s = WordTimeline.starts(t, spans: [0.1...0.2, 1.2...1.3, 1.4...1.6], duration: 4)
        XCTAssertEqual(s[0], 0.1)
        XCTAssertEqual(s[1], 0.2)           // the number fills the gap after "In"
        XCTAssertEqual(s[2], 1.2)
        XCTAssertEqual(s[4], 1.6)
        XCTAssertGreaterThan(s[5], 1.6)
        XCTAssertLessThan(s[5], 4)
        XCTAssertEqual(s, s.sorted())
    }

    func testWrongNumberOfSpansFallsBackToAnEstimate() {
        let t = WordTimeline.tokens("one two three")
        XCTAssertEqual(WordTimeline.starts(t, spans: [0...1], duration: 3), WordTimeline.starts(t, spans: [], duration: 3))
    }

    func testFocusLetter() {
        let focus = ["a", "this", "reading", "“this”", "doomscrolling", "—", ""].map(WordTimeline.focusIndex)
        XCTAssertEqual(focus, [0, 1, 2, 2, 3, 0, 0])
    }

    func testSentenceBefore() {
        let chunks = ["First one here. Second sentence is quite a bit longer.", "Third sentence."]
        func back(_ c: Int, _ o: Int) -> [Int] { let r = Chunker.sentenceBefore(chunks, chunk: c, offset: o); return [r.chunk, r.offset] }
        XCTAssertEqual(back(0, 50), [0, 16]) // well into the second sentence: its start
        XCTAssertEqual(back(0, 20), [0, 0])  // just begun: the one before
        XCTAssertEqual(back(1, 6), [0, 16])  // across chunks
        XCTAssertEqual(back(0, 3), [0, 0])
    }

    func testSentenceBeforeSkipsTheMiddleOfASplitSentence() {
        let chunks = ["Short one.", "The aligner listens to the audio and the exact text,", "then reports when each word starts and ends.", "Last."]
        func back(_ c: Int, _ o: Int) -> [Int] { let r = Chunker.sentenceBefore(chunks, chunk: c, offset: o); return [r.chunk, r.offset] }
        XCTAssertEqual(back(2, 5), [1, 0]) // not the "then…" piece
        XCTAssertEqual(back(1, 4), [0, 0])
        XCTAssertEqual(back(3, 0), [1, 0])
    }

    func testSecondChunkLimit() {
        let text = (1...12).map { "Sentence number \($0) has a few more words in it." }.joined(separator: " ")
        let chunks = Chunker.chunks(text, second: 160)
        XCTAssertLessThanOrEqual(chunks[1].count, 160)
        XCTAssertGreaterThan(chunks[2].count, 160)
        XCTAssertEqual(chunks.joined(separator: " "), text)
    }
}

@MainActor
final class WordClockTests: XCTestCase {
    func testFollowsThePlayerAcrossChunksAndGaps() {
        let clock = WordClock()
        var now = 0.0
        clock.playhead = { now }
        clock.begin(["one two", "three"])
        clock.scheduled(chunk: 0, frames: 12_000, now: 2_400) // the player ran dry for 0.1 s first
        clock.scheduled(chunk: 0, frames: 12_000, now: 2_400)
        clock.setTimes(chunk: 0, spans: [0.1...0.4, 0.6...0.9], duration: 1)
        clock.scheduled(chunk: 1, frames: 24_000, now: 48_000) // underrun: the queue ended at 26 400
        clock.setTimes(chunk: 1, spans: [0...0.5], duration: 1)
        func word(at sample: Double) -> String { now = sample; clock.tick(); return clock.word }
        XCTAssertEqual(word(at: 1_000), "")
        XCTAssertEqual(word(at: 2_400), "one")
        XCTAssertEqual(word(at: 2_400 + 0.59 * 24_000), "one")
        XCTAssertEqual(word(at: 2_400 + 0.61 * 24_000), "two")
        XCTAssertEqual(word(at: 40_000), "two")
        XCTAssertEqual(word(at: 48_000), "three")
        XCTAssertEqual(clock.position.chunk, 1)
        clock.end()
        XCTAssertEqual(clock.word, "")
    }
}
