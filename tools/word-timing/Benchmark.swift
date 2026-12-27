import Foundation
import Speech
import AVFoundation

/// Run from a directory with one sentence per line in texts and zero-based 24 kHz mono Float32 .pcm files.
@main struct Benchmark {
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
        let input = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
        let frames = AVAudioFrameCount(samples.count)
        let pcm = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: frames)!
        pcm.frameLength = frames
        pcm.floatChannelData![0].update(from: samples, count: samples.count)
        let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames * 3)!
        let converter = AVAudioConverter(from: input, to: format)!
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

    struct Row: Encodable {
        let pass, clip: Int
        let words, heard: [String]
        let adaptive, apple, estimated: [Double]
        let total, processing: Double
    }

    static func main() async throws {
        let texts = try String(contentsOfFile: "texts", encoding: .utf8).split(separator: "\n")
        let module = transcriber()
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw CocoaError(.featureUnsupported)
        }
        let now = { ProcessInfo.processInfo.systemUptime }
        for pass in 0...3 {
            for (clip, text) in texts.prefix(20).enumerated() {
                let data = try Data(contentsOf: URL(fileURLWithPath: "\(clip).pcm"))
                let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                let duration = Double(samples.count) / 24_000
                let words = Words.tokens(String(text))
                let start = now()
                let heard = try await recognize(samples, format: format)
                let recognized = now()
                let pauses = Silences.find(samples)
                let adaptive = Adaptive.starts(words: words, duration: duration, pauses: pauses, heard: heard)
                let end = now()
                let estimated = WordTimes.starts(words, duration: duration, pauses: pauses)
                precondition(Adaptive.starts(words: words, duration: duration, pauses: pauses, heard: []) == estimated)
                precondition(adaptive.count == words.count && adaptive == adaptive.sorted())
                precondition(adaptive.allSatisfy { (0...duration).contains($0) })
                let row = Row(pass: pass, clip: clip, words: words.map(\.text), heard: heard.map(\.text),
                              adaptive: adaptive, apple: heard.map(\.time), estimated: estimated,
                              total: end - start, processing: end - recognized)
                print(String(decoding: try JSONEncoder().encode(row), as: UTF8.self))
            }
        }
    }
}
