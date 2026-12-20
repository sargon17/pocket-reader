import Foundation
import NaturalLanguage

/// Splits text into pieces for the engine.
/// The first piece is short (≤ 100 chars) so audio starts fast. Later pieces pack whole
/// sentences up to `max` chars: each request has a fixed overhead, and on this Mac short
/// requests ran ~2× real time but long ones ~5×, which 2× playback needs.
/// `early` limits the second and third piece, for the word reader: word times exist only once a piece
/// is complete, and after short first sentences at 2× the third one plays within 4 s.
/// Sentences longer than the limit are split at clause marks or spaces.
enum Chunker {
    static func chunks(_ text: String, first maxFirst: Int = 100, early maxEarly: Int = 400, max maxLen: Int = 400, min minLen: Int = 40) -> [String] {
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
            let limit = out.isEmpty ? maxFirst : out.count <= 2 ? maxEarly : maxLen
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
    /// sentence, or to the one before it when this one has only just begun. Looks at the whole text,
    /// because a long sentence spans several chunks.
    static func sentenceBefore(_ chunks: [String], chunk: Int, offset: Int, grace: Int = 25) -> (chunk: Int, offset: Int) {
        guard chunks.indices.contains(chunk) else { return (0, 0) }
        let text = chunks.joined(separator: " ")
        var chunkStarts: [Int] = []
        _ = chunks.reduce(0) { chunkStarts.append($0); return $0 + $1.count + 1 }
        let here = chunkStarts[chunk] + offset

        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var current = 0, previous = 0 // sentence starts, as character offsets in `text`
        var index = text.startIndex, at = 0
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            at += text.distance(from: index, to: range.lowerBound)
            index = range.lowerBound
            guard at <= here else { return false }
            (previous, current) = (current, at)
            return true
        }
        let target = here - current > grace ? current : previous
        let goal = chunkStarts.lastIndex { $0 <= target } ?? 0
        return (goal, min(target - chunkStarts[goal], chunks[goal].count))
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
