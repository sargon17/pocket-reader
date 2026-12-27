import Foundation

struct TimingError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

#if canImport(CTinyASR)
import AVFoundation
import CTinyASR

actor TinyASR {
    private var model: OpaquePointer?
    deinit { tinyasr_free(model) }

    private func load() throws {
        guard model == nil else { return }
        let root = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/TinyASR")
        var error = [CChar](repeating: 0, count: 512)
        model = tinyasr_load_file(root.appendingPathComponent("en-es-it-pt.tzf").path,
                                  root.appendingPathComponent("vad.onnx").path, &error, error.count)
        guard let model else { throw TimingError(String(cString: error)) }
        tinyasr_set_threads(model, 4)
    }

    func align(_ tokens: [WordTimeline.Token], samples: [Float]) throws -> [ClosedRange<Double>]? {
        try load()
        var error = [CChar](repeating: 0, count: 512)
        guard let file = tinyasr_file_new(model, "en", 0, &error, error.count) else {
            throw TimingError(String(cString: error))
        }
        defer { tinyasr_file_free(file) }
        let pcm = try resample(samples)
        tinyasr_file_push(file, pcm.floatChannelData![0], Int(pcm.frameLength))
        tinyasr_file_finish(file)
        var words = [RecognizedWord]()
        while let piece = tinyasr_file_next(file) {
            let data = Data(bytes: piece, count: strlen(piece))
            words += try JSONDecoder().decode([RecognizedWord].self, from: data)
        }
        return RecognizedWord.spans(tokens, words: words, duration: Double(samples.count) / 24_000)
    }

    private func resample(_ samples: [Float]) throws -> AVAudioPCMBuffer {
        let input = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
        let output = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let frames = AVAudioFrameCount(samples.count)
        guard frames > 0, let converter = AVAudioConverter(from: input, to: output),
              let source = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: frames),
              let target = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: frames) else {
            throw TimingError("Cannot prepare audio for TinyASR")
        }
        source.frameLength = frames
        source.floatChannelData![0].update(from: samples, count: samples.count)
        var sent = false
        var error: NSError?
        let status = converter.convert(to: target, error: &error) { _, flag in
            if sent { flag.pointee = .endOfStream; return nil }
            sent = true
            flag.pointee = .haveData
            return source
        }
        if let error { throw error }
        guard status != .error, target.frameLength > 0 else { throw TimingError("No converted audio") }
        return target
    }
}
#else
// Bare SwiftPM builds have no Rust library or bundled models.
actor TinyASR {
    func align(_ tokens: [WordTimeline.Token], samples: [Float]) throws -> [ClosedRange<Double>]? {
        throw TimingError("Build with scripts/build-app.sh to enable TinyASR.")
    }
}
#endif
