import Foundation

/// Word starts in seconds. Only the source text determines what is displayed.
public enum Adaptive {
    public struct Mark: Sendable {
        public init(text: String, time: Double) { self.text = text; self.time = time }
        let text: String
        let time: Double
    }

    public static func starts(words: [Token], duration: Double, pauses: [Span], heard: [Mark]) -> [Double] {
        let estimates = WordTimes.starts(words, duration: duration, pauses: pauses)
        guard !words.isEmpty, !heard.isEmpty else { return estimates }
        func key(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let source = words.map { key($0.text) }
        let recognized = heard.map { key($0.text) }
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in recognized.difference(from: source) {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let i, _, _): inserted.insert(i)
            }
        }

        // Treat nearby pauses as acoustic evidence. Reduce the influence of estimated
        // durations on text that expands when spoken, such as prices and acronyms.
        let irregular = words.contains { word in
            word.text.contains(where: \.isNumber) || word.text.filter(\.isUppercase).count >= 2
        }
        let matches = zip(source.indices.filter { !removed.contains($0) },
                          recognized.indices.filter { !inserted.contains($0) })
        var starts = estimates
        var left = -1
        var last = 0.0
        func fill(to right: Int, at end: Double) {
            guard left + 1 < right else { return }
            let from = left < 0 ? 0 : estimates[left]
            let to = right == words.count ? duration : estimates[right]
            for i in (left + 1)..<right {
                let fraction = (estimates[i] - from) / max(to - from, 0.001)
                starts[i] = last + min(1, max(0, fraction)) * (end - last)
            }
        }
        for (i, j) in matches where !source[i].isEmpty {
            guard heard[j].time >= 0 else { continue }
            let apple = heard[j].time + 0.080
            guard apple.isFinite, apple >= 0, apple < duration else { continue }
            let delta = estimates[i] - apple
            let weight = irregular ? 0.2 : 0.5
            var start = apple + weight * max(-0.15, min(0.15, delta))
            if let pause = pauses.min(by: { abs($0.end - apple) < abs($1.end - apple) }),
               pause.end < duration - 0.05, abs(pause.end - apple) <= 0.15,
               abs(pause.end - estimates[i]) <= 0.15 {
                start = pause.end
            }
            guard start > last || left < 0 else { continue }
            fill(to: i, at: start)
            starts[i] = start
            left = i
            last = start
        }
        guard left >= 0 else { return estimates }
        fill(to: words.count, at: duration)
        return starts
    }
}
