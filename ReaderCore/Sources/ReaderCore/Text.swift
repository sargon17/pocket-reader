import Foundation

/// A text as the app keeps it: one paragraph per line. A position is a UTF-16 offset in the whole text,
/// so it means the same in every view, voice and speed, and is what is saved between sessions.
public struct Book: Sendable {
    public struct Paragraph: Sendable, Equatable {
        public let text: String
        public let start: Int
        public let length: Int
        public var end: Int { start + length }
    }

    public let paragraphs: [Paragraph]
    /// The length of the text, with one line break between paragraphs.
    public let length: Int

    public init(_ body: String) {
        var start = 0
        paragraphs = body.split(separator: "\n").map { line in
            let p = Paragraph(text: String(line), start: start, length: line.utf16.count)
            start = p.end + 1
            return p
        }
        length = max(start - 1, 0)
    }

    /// The index of the paragraph that holds `offset`.
    public func paragraph(at offset: Int) -> Int { paragraphs.lastIndex(notAfter: offset) { $0.start } }
}

extension Array {
    /// The index of the last element whose key is at most `value`, or 0. The array is sorted by that key.
    public func lastIndex<K: Comparable>(notAfter value: K, key: (Element) -> K) -> Int {
        var low = 0, high = count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if key(self[mid]) <= value { low = mid } else { high = mid - 1 }
        }
        return low
    }
}

public struct Token: Equatable, Sendable {
    public var text: String
    /// UTF-16 offset in the whole text, and the length of the word there.
    public var offset: Int
    public var length: Int

    public init(text: String, offset: Int, length: Int) {
        self.text = text
        self.offset = offset
        self.length = length
    }
}

public enum Words {
    /// Splits at spaces, after dashes between words, and inside long compounds ("state-of-the-art").
    /// A token with no letter or digit ("—", "•") joins the word before it. Same rules as the Mac app.
    public static func tokens(_ text: String, from base: Int = 0) -> [Token] {
        var out: [Token] = []
        var current = "", start = 0, at = 0
        func flush() {
            defer { current = "" }
            guard !current.isEmpty else { return }
            if !current.contains(where: \.isWordCharacter), let last = out.indices.last {
                out[last].text += " " + current
                out[last].length = base + at - out[last].offset
            } else {
                out.append(Token(text: current, offset: base + start, length: at - start))
            }
        }
        for word in text.split(omittingEmptySubsequences: false, whereSeparator: \.isWhitespace) {
            let long = word.count > 14
            for c in word {
                if current.isEmpty { start = at }
                current.append(c)
                at += c.utf16.count
                if "—–".contains(c) || (long && "-/".contains(c) && current.count > 3) { flush() }
            }
            flush()
            at += 1 // the space: one UTF-16 unit, see Book.clean
        }
        return out
    }

    public enum Pause: Int, Sendable { case none, clause, sentence }

    /// The pause a voice makes after the word.
    public static func pause(after word: String) -> Pause {
        guard let last = word.last(where: { !"\"'”’)] ".contains($0) }) else { return .none }
        return ".!?…".contains(last) ? .sentence : ",;:—–".contains(last) ? .clause : .none
    }

    /// How long to show a word without the voice. Long words and ends of sentences stay longer; over a
    /// page the pace is `wordsPerMinute`.
    public static func seconds(_ word: String, wordsPerMinute: Double) -> Double {
        let averageWeight = 7.1 // of a word in English prose
        let weight = word.reduce(2.0) { $0 + ($1.isNumber ? 4 : $1.isLetter ? 1 : 0) } + [.none: 0, .clause: 3, .sentence: 6][pause(after: word)]!
        return 60 / wordsPerMinute * weight / averageWeight
    }

    /// The letter the eye should rest on, a little left of the middle (as in Spritz): 2nd of 2–5
    /// letters, 3rd of 6–9, 4th of 10–13, then the 5th. Quotes and brackets around the word do not count.
    public static func focusIndex(_ word: String) -> Int {
        let chars = Array(word)
        guard let first = chars.firstIndex(where: \.isWordCharacter), let last = chars.lastIndex(where: \.isWordCharacter) else { return 0 }
        let skip = switch last - first + 1 { case ..<2: 0; case ..<6: 1; case ..<10: 2; case ..<14: 3; default: 4 }
        return first + skip
    }
}

extension Character { var isWordCharacter: Bool { isLetter || isNumber } }

/// A piece of text for the voice. `text` keeps the length of the original, so offsets in it are offsets in the book.
public struct Chunk: Equatable, Sendable {
    public var start: Int
    public var end: Int
    public var text: String
}

extension Book {
    /// The next piece for the voice: whole sentences up to `limit` characters, across short paragraphs.
    public func chunk(from offset: Int, limit: Int) -> Chunk? {
        guard offset < length else { return nil }
        var index = paragraph(at: offset)
        if offset >= paragraphs[index].end { index += 1 }
        guard index < paragraphs.count else { return nil }
        var start = max(offset, paragraphs[index].start)
        if paragraphs[index].text.slice(start - paragraphs[index].start, start - paragraphs[index].start + 1) == " " { start += 1 }
        var end = start, text = ""
        while index < paragraphs.count {
            let p = paragraphs[index], from = max(start, p.start)
            let ends = Sentences.starts(p.text).dropFirst().map { p.start + $0 }.filter { $0 > from } + [p.end]
            guard let fit = ends.last(where: { $0 - start <= limit }) else {
                if text.isEmpty {
                    end = from + Sentences.cut(p.text.slice(from - p.start, p.length), limit: limit)
                    text = p.text.slice(from - p.start, end - p.start)
                }
                break
            }
            text += (text.isEmpty ? "" : " ") + p.text.slice(from - p.start, fit - p.start)
            end = fit
            // Stop inside a long paragraph, and after a heading: without a full stop the voice runs into the next line.
            if fit < p.end || Words.pause(after: p.text) != .sentence { break }
            index += 1
            if index < paragraphs.count { end += 1 } // the line break became the space
        }
        while text.last == " " { text.removeLast() }
        return Chunk(start: start, end: end, text: text)
    }

    /// The start of this sentence, or of the one before when this one has only just begun.
    public func sentence(before offset: Int, grace: Int = 25) -> Int {
        guard !paragraphs.isEmpty else { return 0 }
        let index = paragraph(at: offset), p = paragraphs[index]
        let starts = Sentences.starts(p.text).map { p.start + $0 }
        let i = starts.lastIndex(notAfter: offset) { $0 }
        if offset - starts[i] > grace || (index == 0 && i == 0) { return starts[i] }
        if i > 0 { return starts[i - 1] }
        let before = paragraphs[index - 1]
        return before.start + Sentences.starts(before.text).last!
    }

    /// The start of the next sentence, or the end of the text.
    public func sentence(after offset: Int) -> Int {
        guard !paragraphs.isEmpty else { return 0 }
        let p = paragraphs[paragraph(at: offset)]
        return Sentences.starts(p.text).map { p.start + $0 }.first { $0 > offset } ?? min(p.end + 1, length)
    }

    private static let longest = 1500

    /// One paragraph per line, single spaces, no invisible characters.
    public static func clean(_ raw: String) -> String {
        var out: [String] = []
        let text = raw.replacing(#"[\x{ad}\x{200b}-\x{200d}\x{2060}\x{feff}]"#, with: "")
        for line in text.components(separatedBy: .newlines) {
            var rest = line.replacing(#"\s+"#, with: " ").trimmingCharacters(in: .whitespaces)
            // A huge paragraph (a file without line breaks) is split between sentences, to keep pages light.
            while rest.utf16.count > longest {
                let at = Sentences.starts(rest).last { $0 > 0 && $0 <= longest } ?? Sentences.cut(rest, limit: longest)
                out.append(rest.slice(0, at).trimmingCharacters(in: .whitespaces))
                rest = rest.slice(at, rest.utf16.count).trimmingCharacters(in: .whitespaces)
            }
            if !rest.isEmpty { out.append(rest) }
        }
        return out.joined(separator: "\n")
    }
}

enum Sentences {
    private static let end = try! NSRegularExpression(pattern: #"[.!?…]+["'”’)\]]*\s+(?=["'“‘(\[]?[\p{Lu}\p{N}])"#)
    private static let abbreviation = try! NSRegularExpression(
        pattern: #"(?:^|[\s("“‘])(?:Mr|Mrs|Ms|Dr|Prof|St|Sr|Jr|vs|etc|cf|e\.g|i\.e|No|Vol|Fig|pp?|ed|Capt|Col|Gen|Lt|Sgt|Rev|Hon|[A-Z])\.$"#)

    /// The start of every sentence in a paragraph, as UTF-16 offsets.
    static func starts(_ text: String) -> [Int] {
        let ns = text as NSString
        var out = [0]
        end.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { match, _, _ in
            guard let range = match?.range else { return }
            let from = max(0, range.location - 8) // longer than any abbreviation, with the space before it
            let before = NSRange(location: from, length: range.location + 1 - from)
            if abbreviation.firstMatch(in: text, options: .withTransparentBounds, range: before) == nil { out.append(range.upperBound) }
        }
        return out
    }

    /// Where to cut a sentence longer than `limit`: after a clause mark, else at a space.
    static func cut(_ s: String, limit: Int) -> Int {
        let units = Array(s.utf16)
        guard units.count > limit else { return units.count }
        let marks = Set(";:,—–".utf16)
        if let mark = units[..<limit].lastIndex(where: marks.contains), mark > limit / 4 { return mark + 1 }
        if let space = units[..<limit].lastIndex(of: 32), space > 0 { return space }
        return UTF16.isTrailSurrogate(units[limit]) ? limit - 1 : limit
    }
}

extension String {
    /// The part between two UTF-16 offsets.
    func slice(_ from: Int, _ to: Int) -> String {
        (self as NSString).substring(with: NSRange(location: from, length: max(to - from, 0)))
    }

    func replacing(_ pattern: String, with template: String, options: String.CompareOptions = []) -> String {
        replacingOccurrences(of: pattern, with: template, options: options.union(.regularExpression))
    }
}
