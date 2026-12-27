import AVFoundation
import ReaderCore

/// What a voice makes of a piece of text: audio at 24 kHz mono, then when its words are spoken.
enum SpeechEvent: Sendable {
    case samples([Float])
    /// Silences in the whole piece, for the word times. From Pocket TTS.
    case pauses([Span], audio: [Float])
    /// The start of words: UTF-16 offset in the piece, seconds. From the system voice.
    case marks([(offset: Int, time: Double)])
}

typealias SpeechStream = AsyncThrowingStream<SpeechEvent, Error>

@MainActor
protocol SpeechVoice {
    /// Ending the consumer ends the speech.
    func stream(_ text: String) -> SpeechStream
    /// The most characters of the first pieces that a reading asks for. After them it is 400.
    var firstLimits: [Int] { get }
}

extension SpeechVoice {
    // The first piece is short so that the voice starts soon. The next two are short too: the exact
    // word times exist only once a piece is complete.
    var firstLimits: [Int] { [100, 160, 160] }
}

enum SpeechError: LocalizedError {
    case silent
    var errorDescription: String? { "The Mac voice made no sound." }
}

/// Pocket TTS or Blue, through the engine the menu bar uses too. After the audio it reports the silences in it.
struct PocketVoice: SpeechVoice {
    let engine: SpeechEngine
    let file: URL
    /// Blue makes its own shorter pieces, so it gets whole sentences.
    var firstLimits: [Int] { file.pathExtension == "f32" ? [200, 200, 200] : [100, 160, 160] }

    func stream(_ text: String) -> SpeechStream {
        let audio = engine.stream(text: text, voiceFile: file)
        return SpeechStream { out in
            let task = Task {
                var all: [Float] = []
                do {
                    for try await block in audio {
                        all += block
                        out.yield(.samples(block))
                    }
                    out.yield(.pauses(Silences.find(all), audio: all))
                    out.finish()
                } catch { out.finish(throwing: error) }
            }
            out.onTermination = { _ in task.cancel() }
        }
    }
}

/// The voice of the Mac, as the backup. It writes its audio to us, so playback, speed and the word on
/// screen work as with Pocket TTS.
struct SystemVoice: SpeechVoice {
    func stream(_ text: String) -> SpeechStream {
        SpeechStream { out in
            let job = Job(out)
            out.onTermination = { _ in DispatchQueue.main.async { job.synthesizer.stopSpeaking(at: .immediate) } }
            DispatchQueue.main.async { job.start(text) }
        }
    }

    /// The best installed English voice: premium, then enhanced, then the default one.
    nonisolated static let best: AVSpeechSynthesisVoice? = {
        let code = AVSpeechSynthesisVoice.currentLanguageCode(), language = code.hasPrefix("en") ? code : "en-US"
        let good = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("en") && $0.quality != .default }
        return good.max { ($0.quality.rawValue, $0.language == language ? 1 : 0) < ($1.quality.rawValue, $1.language == language ? 1 : 0) }
            ?? AVSpeechSynthesisVoice(language: language)
    }()

    /// The synthesizer calls back on its own queue, one call at a time.
    private final class Job: @unchecked Sendable {
        let synthesizer = AVSpeechSynthesizer()
        private let out: SpeechStream.Continuation
        private let target = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
        private var converter: AVAudioConverter?
        private var bytesPerSecond = 0.0
        private var marks: [(offset: Int, byte: Int)] = []
        private var heard = false

        init(_ out: SpeechStream.Continuation) { self.out = out }

        func start(_ text: String) {
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = SystemVoice.best
            synthesizer.write(utterance, toBufferCallback: { [self] buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                pcm.frameLength == 0 ? finish() : add(pcm)
            }, toMarkerCallback: { [self] markers in
                for m in markers where m.mark == .word { marks.append((m.textRange.location, Int(m.byteSampleOffset))) }
            })
        }

        private func add(_ pcm: AVAudioPCMBuffer) {
            let source = pcm.format
            if converter == nil {
                converter = AVAudioConverter(from: source, to: target)
                bytesPerSecond = source.sampleRate * Double(source.streamDescription.pointee.mBytesPerFrame)
            }
            let room = AVAudioFrameCount(Double(pcm.frameLength) * target.sampleRate / source.sampleRate) + 64
            guard let converter, let result = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: room) else { return }
            var given = false
            converter.convert(to: result, error: nil) { _, status in
                status.pointee = given ? .noDataNow : .haveData
                defer { given = true }
                return given ? nil : pcm
            }
            guard result.frameLength > 0, let data = result.floatChannelData else { return }
            heard = true
            out.yield(.samples(Array(UnsafeBufferPointer(start: data[0], count: Int(result.frameLength)))))
        }

        private func finish() {
            guard heard else { out.finish(throwing: SpeechError.silent); return }
            out.yield(.marks(marks.map { ($0.offset, Double($0.byte) / bytesPerSecond) }))
            out.finish()
        }
    }
}
