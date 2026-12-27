import AVFoundation
import Speech
#if canImport(ReaderCore)
import ReaderCore
#endif

enum AppleSpeech {
    static func transcriber() -> SpeechTranscriber {
        SpeechTranscriber(locale: Locale(identifier: "en-US"), transcriptionOptions: [],
                          reportingOptions: [], attributeOptions: [.audioTimeRange])
    }

    static func recognize(_ samples: [Float], format: AVAudioFormat) async throws -> [Adaptive.Mark] {
        let module = transcriber()
        let analyzer = SpeechAnalyzer(modules: [module])
        let results = Task {
            var marks = [Adaptive.Mark]()
            for try await part in module.results {
                for run in part.text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    let word = String(part.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !word.isEmpty { marks.append(.init(text: word, time: range.start.seconds)) }
                }
            }
            return marks
        }
        defer { results.cancel() }
        guard let input = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1) else { throw CocoaError(.featureUnsupported) }
        let frames = AVAudioFrameCount(samples.count)
        guard frames > 0, let pcm = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: frames),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames * 3),
              let converter = AVAudioConverter(from: input, to: format) else { throw CocoaError(.featureUnsupported) }
        pcm.frameLength = frames
        pcm.floatChannelData![0].update(from: samples, count: samples.count)
        var sent = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, flag in
            if sent { flag.pointee = .endOfStream; return nil }
            sent = true
            flag.pointee = .haveData
            return pcm
        }
        if let error { throw error }
        guard status != .error, output.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let stream = AsyncStream<AnalyzerInput> { c in
            c.yield(AnalyzerInput(buffer: output))
            c.finish()
        }
        _ = try await analyzer.analyzeSequence(stream)
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await results.value
    }
}
