public struct Span: Equatable, Sendable {
    public var start: Double, end: Double
    public init(_ start: Double, _ end: Double) { self.start = start; self.end = end }
}

/// When each word of a chunk is spoken. The voice does not report it, so the words share the speech by
/// length, and the silences heard in the audio pin the words that follow a pause.
///
/// Measured on 2026-12-20 against a forced aligner, 1561 words of two novels, Michael: half of the words are
/// within 54 ms and 90 % within 171 ms. Without the silences it is 382 ms and 996 ms. The numbers below are
/// tuned on that audio.
public enum WordTimes {
    /// The start of every word, in seconds.
    public static func starts(_ words: [Token], duration: Double, pauses: [Span]) -> [Double] {
        guard !words.isEmpty else { return [] }
        var from = 0.0, to = duration
        var inner: [Span] = []
        for p in pauses {
            if p.start < 0.05 { from = p.end } else if p.end > duration - 0.05 { to = p.start } else { inner.append(p) }
        }
        let lengths = words.map { length($0.text) }
        var out: [Double] = []
        for (word, span) in match(words, lengths, inner, from, to) + [(words.count, Span(to, to))] {
            let part = lengths[out.count..<word]
            let scale = max(span.start - from, 0) / max(part.reduce(0, +), 1)
            for w in part { out.append(from); from += w * scale }
            from = span.end
        }
        return out
    }

    private static let short: Set<String> = ["the", "a", "an", "of", "to", "in", "and", "or", "but", "is", "was", "as", "at", "by", "for", "on",
                                             "it", "his", "her", "he", "she", "with", "from", "that", "had", "be", "i", "you", "my"]

    /// How long a word takes to say, relative to the others. Digits are read out as words.
    private static func length(_ word: String) -> Double {
        let letters = word.lowercased().filter { $0.isLetter || $0 == "'" || $0 == "’" }
        var syllables = 0, inVowels = false
        for c in letters.hasSuffix("e") ? letters.dropLast() : letters[...] {
            let vowel = "aeiouy".contains(c)
            if vowel, !inVowels { syllables += 1 }
            inVowels = vowel
        }
        let digits = word.filter(\.isNumber).count
        let sounds = 1 + 1.2 * Double(max(syllables, digits > 0 ? 0 : 1)) + 0.7 * Double(letters.count) + 4 * Double(digits)
        return short.contains(letters) ? sounds * 0.75 : sounds
    }

    /// Pairs silences with the gaps between words, in order: the cheapest pairing, where cost is the distance
    /// to the estimated time, and a gap without punctuation costs extra. Either side may stay unpaired.
    private static func match(_ words: [Token], _ lengths: [Double], _ pauses: [Span], _ from: Double, _ to: Double) -> [(word: Int, span: Span)] {
        guard !pauses.isEmpty, words.count > 1 else { return [] }
        let silence = pauses.reduce(0) { $0 + $1.end - $1.start }
        let perUnit = max(to - from - silence, 0.1) / lengths.reduce(0, +)
        var spoken = 0.0, quiet = 0.0
        let before = lengths.dropLast().map { spoken += $0; return spoken * perUnit } // speech before gap g
        let heard = pauses.map { p in defer { quiet += p.end - p.start }; return p.start - from - quiet }
        let marks = words.dropLast().map { Words.pause(after: $0.text) }

        // cost[p][g]: the best cost with the first p silences and the first g gaps settled.
        enum Step { case gap, pause, pair }
        var cost = [[Double]](repeating: [Double](repeating: 0, count: marks.count + 1), count: pauses.count + 1)
        var step = [[Step]](repeating: [Step](repeating: .gap, count: marks.count + 1), count: pauses.count + 1)
        for p in 0...pauses.count {
            for g in 0...marks.count where p + g > 0 {
                var best = Double.infinity
                func consider(_ c: Double, _ s: Step) { if c < best { best = c; step[p][g] = s } }
                if g > 0 { consider(cost[p][g - 1] + (marks[g - 1] == .sentence ? 0.8 : marks[g - 1] == .clause ? 0.15 : 0), .gap) }
                if p > 0 { consider(cost[p - 1][g] + 0.6 * min(1, (pauses[p - 1].end - pauses[p - 1].start) / 0.4), .pause) }
                if p > 0, g > 0 {
                    consider(cost[p - 1][g - 1] + abs(before[g - 1] - heard[p - 1]) + (marks[g - 1] == .none ? 0.4 : 0), .pair)
                }
                cost[p][g] = best
            }
        }
        var out: [(Int, Span)] = [], p = pauses.count, g = marks.count
        while p + g > 0 {
            switch step[p][g] {
            case .gap: g -= 1
            case .pause: p -= 1
            case .pair: out.append((g, pauses[p - 1])); p -= 1; g -= 1
            }
        }
        return out.reversed()
    }
}
