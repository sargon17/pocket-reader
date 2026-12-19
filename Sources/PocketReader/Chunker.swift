import Foundation
import NaturalLanguage

/// Splits text into pieces for the engine.
/// The first piece is short (≤ 100 chars) so audio starts fast. Later pieces pack whole
/// sentences up to `max` chars: each request has a fixed overhead, and on this Mac short
/// requests ran ~2× real time but long ones ~5×, which 2× playback needs.
/// `second` limits the second piece, for the word reader: word times exist only once a piece is complete,
/// and the second one starts playing soon after the first.
/// Sentences longer than the limit are split at clause marks or spaces.
enum Chunker {
    static func chunks(_ text: String, first maxFirst: Int = 100, second maxSecond: Int = 400, max maxLen: Int = 400, min minLen: Int = 40) -> [String] {
        let clean = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return [] }

        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = clean
        var sentences: [String] = []
        tokenizer.enumerateTokens(in: clean.startIndex..<clean.endIndex) { range, _ in
            let s = clean[range].replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            if !s.isEmpty { sentences.append(s) }
            return true
        }

        var out: [String] = []
        var current = ""
        for sentence in sentences {
            let limit = out.isEmpty ? maxFirst : out.count == 1 ? maxSecond : maxLen
            for piece in split(sentence, limit: limit) {
                if current.isEmpty {
                    current = piece
                } else if (!out.isEmpty || current.count < minLen) && current.count + 1 + piece.count <= limit {
                    current += " " + piece
                } else {
                    out.append(current)
                    current = piece
                }
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// Where "back one sentence" goes from a character `offset` in `chunks[chunk]`: to the start of this
    /// sentence, or to the one before it when this one has only just begun.
    static func sentenceBefore(_ chunks: [String], chunk: Int, offset: Int, grace: Int = 25) -> (chunk: Int, offset: Int) {
        guard chunks.indices.contains(chunk) else { return (0, 0) }
        let starts = sentenceStarts(chunks[chunk])
        let current = starts.lastIndex { $0 <= offset } ?? 0
        if offset - starts[current] > grace { return (chunk, starts[current]) }
        if current > 0 { return (chunk, starts[current - 1]) }
        return chunk > 0 ? (chunk - 1, sentenceStarts(chunks[chunk - 1]).last!) : (0, 0)
    }

    /// Character offsets of the sentences in `text`; never empty.
    private static func sentenceStarts(_ text: String) -> [Int] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        let starts = tokenizer.tokens(for: text.startIndex..<text.endIndex)
            .map { text.distance(from: text.startIndex, to: $0.lowerBound) }
        return starts.isEmpty ? [0] : starts
    }

    /// Splits one over-long sentence at ; : , — or, as a last resort, at a space.
    static func split(_ s: String, limit: Int) -> [String] {
        guard s.count > limit else { return [s] }
        var rest = Substring(s)
        var parts: [String] = []
        while rest.count > limit {
            let window = rest.prefix(limit)
            let cut = window.lastIndex(where: { ";:,—–".contains($0) }).map { rest.index(after: $0) }
                ?? window.lastIndex(of: " ")
                ?? window.endIndex
            let head = rest[..<cut].trimmingCharacters(in: .whitespaces)
            if !head.isEmpty { parts.append(head) }
            rest = rest[cut...].drop(while: { $0 == " " })
        }
        let tail = rest.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { parts.append(tail) }
        return parts
    }
}
