import XCTest
@testable import PocketReader

final class ChunkerTests: XCTestCase {
    func testSplitsSentencesAndMergesShortOnes() {
        let c = Chunker.chunks("Hi. This is the first real sentence of the test. And here is a second one, which is also long enough.")
        XCTAssertEqual(c.first, "Hi. This is the first real sentence of the test.")
        XCTAssertEqual(c.count, 2)
    }

    func testLaterSentencesArePacked() {
        let s = Array(repeating: "This sentence has exactly fifty characters in it.", count: 10).joined(separator: " ")
        let c = Chunker.chunks(s)
        XCTAssertEqual(c.count, 3) // 100 + 400 + 50ish
        XCTAssertTrue(c.dropFirst().allSatisfy { $0.count <= 400 })
    }

    func testEarlyLimitCoversTheSecondAndThirdPiece() {
        let s = Array(repeating: "This sentence has exactly fifty characters in it.", count: 20).joined(separator: " ")
        let c = Chunker.chunks(s, early: 160)
        XCTAssertTrue(c[1...2].allSatisfy { $0.count <= 160 })
        XCTAssertGreaterThan(c[3].count, 160)
        XCTAssertEqual(c.joined(separator: " "), s)
    }

    func testLongSentenceIsSplitUnderLimit() {
        let long = Array(repeating: "word", count: 200).joined(separator: " ") + "."
        let c = Chunker.chunks(long)
        XCTAssertTrue(c.allSatisfy { $0.count <= 400 })
        XCTAssertLessThanOrEqual(c[0].count, 100)
        XCTAssertEqual(c.joined(separator: " "), long)
    }

    func testEmpty() { XCTAssertEqual(Chunker.chunks("  \n "), []) }
}
