import Foundation

/// A chapter starts at a UTF-16 offset in the cleaned text. Level 0 is a part or chapter, 1 a section in it.
public struct Chapter: Codable, Equatable, Sendable {
    public var title: String
    public var start: Int
    public var level: Int

    public init(title: String, start: Int, level: Int) {
        self.title = title
        self.start = start
        self.level = level
    }
}

/// The pages of a text: the real ones of a PDF, else pages of about 250 words.
public struct Pages: Equatable, Sendable {
    public static let units = 1500
    private let starts: [Int]
    public let count: Int
    /// The average length of a page, to turn read text into pages.
    public let length: Double

    public init(starts: [Int], textLength: Int) {
        self.starts = starts
        count = starts.isEmpty ? max((textLength + Self.units - 1) / Self.units, 1) : starts.count
        length = starts.isEmpty ? Double(Self.units) : max(Double(textLength) / Double(starts.count), 1)
    }

    /// The page that holds the offset, from 1.
    public func number(at offset: Int) -> Int {
        starts.isEmpty ? min(offset / Self.units + 1, count) : starts.lastIndex(notAfter: offset) { $0 } + 1
    }
}

extension Book {
    /// The sentence that holds the offset.
    public func sentence(at offset: Int) -> Range<Int> {
        guard !paragraphs.isEmpty else { return 0..<0 }
        let p = paragraphs[paragraph(at: offset)]
        let starts = Sentences.starts(p.text).map { p.start + $0 }
        let i = starts.lastIndex(notAfter: offset) { $0 }
        return starts[i]..<(i + 1 < starts.count ? starts[i + 1] : p.end)
    }
}
