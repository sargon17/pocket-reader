import Foundation
import Speech
import AVFoundation

/// Run from a directory with one sentence per line in texts and zero-based 24 kHz mono Float32 .pcm files.
@main struct Benchmark {
    struct Row: Encodable {
        let pass, clip: Int
        let words, heard: [String]
        let adaptive, apple, estimated: [Double]
        let total, processing: Double
    }

    static func main() async throws {
        let texts = try String(contentsOfFile: "texts", encoding: .utf8).split(separator: "\n")
        let module = AppleSpeech.transcriber()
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
                let heard = try await AppleSpeech.recognize(samples, format: format)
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
