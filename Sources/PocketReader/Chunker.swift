import Foundation
import NaturalLanguage

/// Splits text into sentence-sized pieces for the TTS server.
/// Short sentences are merged so each request has enough context; long ones are split at
/// clause marks or spaces so the first audio starts quickly.
enum Chunker {
    static func chunks(_ text: String, first maxFirst: Int = 100, max maxLen: Int = 320, min minLen: Int = 40) -> [String] {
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
            let limit = out.isEmpty ? maxFirst : maxLen
            for piece in split(sentence, limit: limit) {
                if current.isEmpty {
                    current = piece
                } else if current.count < minLen && current.count + 1 + piece.count <= limit {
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
