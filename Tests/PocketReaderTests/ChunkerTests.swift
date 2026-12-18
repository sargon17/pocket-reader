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

    func testLongSentenceIsSplitUnderLimit() {
        let long = Array(repeating: "word", count: 200).joined(separator: " ") + "."
        let c = Chunker.chunks(long)
        XCTAssertTrue(c.allSatisfy { $0.count <= 400 })
        XCTAssertLessThanOrEqual(c[0].count, 100)
        XCTAssertEqual(c.joined(separator: " "), long)
    }

    func testEmpty() { XCTAssertEqual(Chunker.chunks("  \n "), []) }

    func testWAVHeaderStripped() {
        var p = WAVStreamParser()
        var h: [UInt8] = Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WAVEfmt ".utf8) + [16, 0, 0, 0] + Array(repeating: 0, count: 16)
        h += Array("data".utf8) + [0xFF, 0xFF, 0xFF, 0x7F]
        let a = p.feed(Array(h.prefix(20)))
        let b = p.feed(Array(h.dropFirst(20)) + [1, 2, 3])
        let c = p.feed([4])
        XCTAssertEqual(a.count, 0)
        XCTAssertEqual(Array(b) + Array(c), [1, 2, 3, 4])
    }
}
