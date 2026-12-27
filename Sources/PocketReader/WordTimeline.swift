import Foundation

/// Pure logic of the word reader: which words to show for a chunk, when each one starts,
/// and which letter to hold still.
enum WordTimeline {
    struct Token: Equatable {
        var text: String
        /// Character offset in the chunk.
        var offset: Int
        /// The word as the aligner needs it: a–z and apostrophes. Empty for numbers, symbols and
        /// words in other scripts, which the aligner cannot time.
        var spoken: String { Self.romanized(text) }

        private static func romanized(_ s: String) -> String {
            let plain = s.replacingOccurrences(of: "’", with: "'").decomposedStringWithCompatibilityMapping.lowercased()
            let kept = String(plain.unicodeScalars.filter { ("a"..."z").contains($0) || $0 == "'" })
            return kept.contains { $0 != "'" } ? kept : ""
        }

        /// How long the word takes to say, relative to the others. Digits are read out as words,
        /// and punctuation brings a pause.
        var weight: Double {
            var w = 2.0
            for c in text { w += c.isNumber ? 4 : c.isLetter ? 1 : 0 }
            if let last = text.last { w += ".!?…".contains(last) ? 6 : ",;:—–".contains(last) ? 3 : 0 }
            return w
        }
    }

    /// Splits at spaces, after dashes between words, and inside long compounds ("state-of-the-art").
    /// A token with no letter or digit ("—", "•") joins the word before it.
    static func tokens(_ chunk: String) -> [Token] {
        var out: [Token] = []
        var current = "", start = 0
        func flush() {
            defer { current = "" }
            guard !current.isEmpty else { return }
            if !current.contains(where: { $0.isLetter || $0.isNumber }), let last = out.indices.last {
                out[last].text += " " + current
            } else {
                out.append(Token(text: current, offset: start))
            }
        }
        for word in chunk.enumerated().split(whereSeparator: { $0.element.isWhitespace }) {
            let long = word.count > 14
            for (offset, c) in word {
                if current.isEmpty { start = offset }
                current.append(c)
                let isLast = offset == word.last?.offset
                if !isLast, "—–".contains(c) || (long && "-/".contains(c) && current.count > 3) { flush() }
            }
            flush()
        }
        return out
    }

    /// The start of every token, in seconds. `spans` are the aligner's times for the tokens with a
    /// `spoken` form, in order; pass [] to estimate them all. Tokens without a time share the gap
    /// between their neighbours by weight.
    static func starts(_ tokens: [Token], spans: [ClosedRange<Double>], duration: Double) -> [Double] {
        // Recognizers can also time numbers. MMS only supplies spans for spoken forms.
        if spans.count == tokens.count { return spans.map(\.lowerBound) }
        var times = [ClosedRange<Double>?](repeating: nil, count: tokens.count)
        let timed = tokens.indices.filter { !tokens[$0].spoken.isEmpty }
        if spans.count == timed.count { for (i, span) in zip(timed, spans) { times[i] = span } }

        return interpolate(tokens, times: times, duration: duration)
    }

    static func interpolate(_ tokens: [Token], times: [ClosedRange<Double>?], duration: Double) -> [Double] {
        var out = [Double](repeating: 0, count: tokens.count)
        var i = 0, from = 0.0
        while i < tokens.count {
            if let t = times[i] { out[i] = t.lowerBound; from = t.upperBound; i += 1; continue }
            let end = times[i...].firstIndex { $0 != nil } ?? tokens.count
            let to = end < tokens.count ? times[end]!.lowerBound : max(duration, from)
            let total = tokens[i..<end].reduce(0) { $0 + $1.weight }
            var at = from
            for j in i..<end { out[j] = at; at += (to - from) * tokens[j].weight / total }
            i = end
        }
        return out
    }

    /// The letter the eye should rest on, a little left of the middle (as in Spritz): 2nd of 2–5
    /// letters, 3rd of 6–9, 4th of 10–13, then the 5th. Quotes and brackets around the word do not count.
    static func focusIndex(_ word: String) -> Int {
        let chars = Array(word)
        guard let first = chars.firstIndex(where: { $0.isLetter || $0.isNumber }),
              let last = chars.lastIndex(where: { $0.isLetter || $0.isNumber }) else { return 0 }
        let skip = switch last - first + 1 { case ..<2: 0; case ..<6: 1; case ..<10: 2; case ..<14: 3; default: 4 }
        return first + skip
    }
}

/// Turns the player's position into the word being spoken, and publishes it when it changes.
/// Its own object, not part of `Speaker`, so a new word redraws only the word panel.
@MainActor
final class WordClock: ObservableObject {
    static let sampleRate = 24_000.0
    /// Speaking time per character, used until a chunk's real length is known.
    private static let secondsPerCharacter = 0.07

    struct Track { var tokens: [WordTimeline.Token]; var starts: [Double] }
    /// A scheduled piece of audio: `frames` samples of `chunk` from `offset`, heard from `start` on the player's clock.
    struct Segment { var chunk: Int; var offset: Double; var start: Double; var frames: Double }

    @Published private(set) var word = ""
    /// Chunk and character offset of the word on screen.
    private(set) var position = (chunk: 0, offset: 0)
    /// The sample being heard now, or nil while nothing plays. Set by `Speaker`.
    var playhead: () -> Double? = { nil }
    /// The word is followed only while someone looks at it.
    var isRunning = false { didSet { if isRunning != oldValue { updateTimer() } } }

    private var tracks: [Int: Track] = [:]
    private var chunks: [String] = []
    private var segments: [Segment] = []
    private var timer: Timer?

    func begin(_ chunks: [String], at first: Int = 0) {
        self.chunks = chunks
        tracks = [:]; segments = []
        position = (first, 0)
        word = ""
        updateTimer()
    }

    func end() { begin([]) }

    /// `now` is the sample the player renders next: audio queued on a dry player starts there.
    func scheduled(chunk: Int, frames: Int, now: Double) {
        let last = segments.last
        let offset = last.map { $0.chunk == chunk ? $0.offset + $0.frames : 0 } ?? 0
        segments.append(Segment(chunk: chunk, offset: offset, start: max(last.map { $0.start + $0.frames } ?? 0, now),
                                frames: Double(frames)))
    }

    /// Sets the word times of a chunk: aligned ones, or an estimate when `spans` is empty.
    func setTimes(chunk: Int, spans: [ClosedRange<Double>], duration: Double) {
        guard chunks.indices.contains(chunk) else { return }
        let tokens = tracks[chunk]?.tokens ?? WordTimeline.tokens(chunks[chunk])
        tracks[chunk] = Track(tokens: tokens, starts: WordTimeline.starts(tokens, spans: spans, duration: duration))
    }

    func tick() {
        guard let now = playhead() else { return }
        while segments.count > 1, segments[1].start <= now { segments.removeFirst() }
        guard let s = segments.first, s.start <= now else { return }
        if tracks[s.chunk] == nil {
            setTimes(chunk: s.chunk, spans: [], duration: Double(chunks[s.chunk].count) * Self.secondsPerCharacter)
        }
        guard let track = tracks[s.chunk], !track.tokens.isEmpty else { return }
        let time = (s.offset + min(now - s.start, s.frames)) / Self.sampleRate
        let token = track.tokens[max((track.starts.firstIndex { $0 > time } ?? track.starts.count) - 1, 0)]
        position = (s.chunk, token.offset)
        if word != token.text { word = token.text }
    }

    private func updateTimer() {
        timer?.invalidate(); timer = nil
        guard isRunning, !chunks.isEmpty else { return }
        let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common) // also while a menu is open
        timer = t
    }
}
