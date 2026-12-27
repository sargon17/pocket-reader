import Foundation

struct RecognizedWord: Decodable {
    let text: String
    let start: Double
    let end: Double

    // Keep the original display tokens. A sequence diff retains ordered anchors even after
    // an insertion or deletion. Unmatched words share the gap between adjacent anchors.
    static func spans(_ tokens: [WordTimeline.Token], words: [Self], duration: Double) -> [ClosedRange<Double>]? {
        func key(_ text: String) -> String {
            text.lowercased().filter { $0.isLetter || $0.isNumber }
        }
        let source = tokens.map { key($0.text) }
        let heard = words.map { key($0.text) }
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in heard.difference(from: source) {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let i, _, _): inserted.insert(i)
            }
        }
        let matches = zip(source.indices.filter { !removed.contains($0) },
                          heard.indices.filter { !inserted.contains($0) })
        var times = [ClosedRange<Double>?](repeating: nil, count: tokens.count)
        var previous = 0.0, count = 0
        for (i, j) in matches where !source[i].isEmpty {
            let word = words[j]
            guard word.start >= previous, word.start <= word.end, word.end <= duration + 0.1,
                  word.start < duration else { continue }
            previous = min(duration, word.end)
            times[i] = word.start...previous
            count += 1
        }
        guard count > 0, count * 2 >= tokens.count else { return nil }
        let starts = WordTimeline.interpolate(tokens, times: times, duration: duration)
        return zip(starts, starts.dropFirst() + [duration]).map { $0...$1 }
    }
}
