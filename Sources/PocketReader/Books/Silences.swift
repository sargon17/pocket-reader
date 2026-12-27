import Accelerate
#if canImport(ReaderCore)
import ReaderCore
#endif

/// The quiet parts of speech. Quiet is under 5 % of the loud parts, in frames of 10 ms. Quiet parts less than
/// 90 ms apart are one silence, and a silence is at least 80 ms. Tuned together with `WordTimes` in ReaderCore,
/// and the same as `ps_pauses` in the iPhone app.
enum Silences {
    static func find(_ samples: [Float], sampleRate: Double = 24_000) -> [Span] {
        let frame = Int(sampleRate / 100)
        let level: [Float] = stride(from: 0, to: samples.count - frame + 1, by: frame).map { i in
            samples.withUnsafeBufferPointer { vDSP.rootMeanSquare(UnsafeBufferPointer(rebasing: $0[i..<i + frame])) }
        }
        guard !level.isEmpty else { return [] }
        let limit = level.sorted()[level.count * 9 / 10] * 0.05
        var quiet: [Span] = []
        var i = 0
        while i < level.count {
            var j = i
            while j < level.count, level[j] < limit { j += 1 }
            if j - i >= 3 {
                let span = Span(Double(i) / 100, Double(j) / 100)
                if let last = quiet.last, span.start - last.end <= 0.09 { quiet[quiet.count - 1].end = span.end } else { quiet.append(span) }
            }
            i = max(j, i + 1)
        }
        return quiet.filter { $0.end - $0.start >= 0.08 }
    }
}
