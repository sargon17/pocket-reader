import AVFoundation
import Observation
import ReaderCore

/// Reads a book aloud from a position: asks the voice for one piece after another and plays the samples
/// through AVAudioPlayerNode → AVAudioUnitTimePitch, which changes the speed and keeps the pitch.
/// The player's clock tells which word is heard. The same design as `Speaker`, with positions in a book.
@Observable @MainActor
final class BookSpeaker {
    enum State { case idle, loading, speaking, paused }

    private(set) var state: State = .idle
    @ObservationIgnored var rate: Float = 1 { didSet { applyRate() } }
    /// The word being heard, as an offset in the book.
    @ObservationIgnored var onWord: (Int) -> Void = { _ in }
    /// The whole text was read.
    @ObservationIgnored var onEnd: () -> Void = {}
    @ObservationIgnored var onError: (Error) -> Void = { _ in }

    private static let sampleRate = 24_000.0
    @ObservationIgnored private let timing = AppleTiming()
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
    private var task: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    /// Changes with each reading, so that late callbacks of an older one are ignored.
    private var session = 0
    private var producerDone = false

    private struct Piece { var words: [Token]; var starts: [Double] }
    /// Audio on the player's clock: `frames` samples of a piece from `offset`, heard from `start`.
    private struct Segment { var piece: Int; var offset: Double; var start: Double; var frames: Double }
    private var pieces: [Int: Piece] = [:]
    private var segments: [Segment] = []
    private var pendingFrames = 0
    private var pendingBuffers = 0

    init() {
        engine.attach(player)
        engine.attach(timePitch)
        engine.connect(player, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        timePitch.overlap = 16 // smoother stretching of speech than the default 8
        applyRate()
    }

    /// At 1× the unit is bypassed, so normal speed is the voice as it was made.
    private func applyRate() {
        timePitch.rate = rate
        timePitch.bypass = abs(rate - 1) < 0.001
    }

    /// `pauses`: seconds of silence before the paragraphs that start at these offsets (headings).
    func play(_ book: Book, from offset: Int, voice: any SpeechVoice, pauses: [Int: Double] = [:]) {
        stop()
        do { try engine.start() } catch { onError(error); return }
        session += 1
        let session = session
        state = .loading
        player.play()
        startTicker()
        task = Task { [weak self] in
            var at = offset, index = 0
            let limits = voice.firstLimits
            while let chunk = book.chunk(from: at, limit: index < limits.count ? limits[index] : 400, breaks: Set(pauses.keys)) {
                while let self, self.session == session, self.pendingFrames > Int(40 * Self.sampleRate) { try? await Task.sleep(for: .milliseconds(200)) }
                guard let self, self.session == session else { return }
                if index > 0, let silence = pauses[chunk.start] { self.schedule([Float](repeating: 0, count: Int(silence * Self.sampleRate)), piece: -1) }
                do { try await self.speak(chunk, index: index, voice: voice, session: session) } catch {
                    guard self.session == session, !(error is CancellationError) else { return }
                    Log.info("book: speech failed: \(error.localizedDescription)")
                    self.stop()
                    self.onError(error)
                    return
                }
                at = chunk.end
                index += 1
            }
            guard let self, self.session == session else { return }
            self.producerDone = true
            self.finishIfDone()
        }
    }

    private func speak(_ chunk: Chunk, index: Int, voice: any SpeechVoice, session: Int) async throws {
        let words = Words.tokens(chunk.text, from: chunk.start)
        let guess = Double(chunk.text.count) * 0.059 // seconds per character, measured with Michael
        pieces[index] = Piece(words: words, starts: WordTimes.starts(words, duration: guess, pauses: []))
        var waiting: [Float] = [], total = 0
        for try await event in voice.stream(chunk.text) {
            guard self.session == session else { throw CancellationError() }
            switch event {
            case .samples(let samples):
                waiting += samples
                total += samples.count
                // Blocks of a quarter second, so that playback does not start dry.
                if waiting.count >= 6_000 { schedule(waiting, piece: index); waiting = [] }
            case .pauses(let pauses, let audio):
                pieces[index]?.starts = WordTimes.starts(words, duration: Double(total) / Self.sampleRate, pauses: pauses)
                timing.refine(words, samples: audio, pauses: pauses) { [weak self] starts in
                    guard let self, self.session == session else { return }
                    self.pieces[index]?.starts = starts
                }
            case .marks(let marks) where !marks.isEmpty:
                pieces[index]?.starts = words.map { word in marks[marks.lastIndex(notAfter: word.offset - chunk.start) { $0.offset }].time }
            case .marks: break
            }
        }
        guard self.session == session else { throw CancellationError() }
        if !waiting.isEmpty { schedule(waiting, piece: index) }
    }

    private func schedule(_ samples: [Float], piece: Int) {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].update(from: samples, count: samples.count)
        let last = segments.last
        // Audio queued on a player that ran dry starts at the sample the player renders next.
        segments.append(Segment(piece: piece, offset: last.map { $0.piece == piece ? $0.offset + $0.frames : 0 } ?? 0,
                                start: max(last.map { $0.start + $0.frames } ?? 0, rendered()?.sample ?? 0), frames: Double(samples.count)))
        pendingFrames += samples.count
        pendingBuffers += 1
        let session = session, count = samples.count
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.session == session else { return }
                self.pendingFrames -= count
                self.pendingBuffers -= 1
                if self.pendingBuffers == 0, !self.producerDone { Log.info("book: playback waits for the voice") }
                self.finishIfDone()
            }
        }
        if state == .loading { state = .speaking }
    }

    private func finishIfDone() {
        guard producerDone, pendingBuffers == 0 else { return }
        stop()
        onEnd()
    }

    func pause() {
        guard state == .speaking || state == .loading else { return }
        player.pause()
        engine.pause() // else the audio hardware stays on
        ticker?.cancel()
        state = .paused
    }

    /// False when the audio system lost the reading: play again from the position instead.
    func resume() -> Bool {
        guard state == .paused else { return false }
        do { try engine.start() } catch { return false }
        player.play()
        startTicker()
        state = .speaking
        return true
    }

    func stop() {
        timing.cancel()
        session += 1
        task?.cancel(); task = nil
        ticker?.cancel(); ticker = nil
        player.stop()
        engine.stop()
        pieces = [:]; segments = []
        pendingFrames = 0; pendingBuffers = 0
        producerDone = false
        if state != .idle { state = .idle }
    }

    // MARK: The word being heard

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func tick() {
        guard let now = heardSample() else { return }
        while segments.count > 1, segments[1].start <= now {
            let done = segments.removeFirst()
            if done.piece != segments[0].piece { pieces[done.piece] = nil }
        }
        guard let segment = segments.first, segment.start <= now, let piece = pieces[segment.piece], !piece.words.isEmpty else { return }
        let time = (segment.offset + min(now - segment.start, segment.frames)) / Self.sampleRate
        onWord(piece.words[piece.starts.lastIndex(notAfter: time) { $0 }].offset)
    }

    /// The player's own clock: how many samples it has rendered, or nil when it does not play.
    private func rendered() -> (sample: Double, at: AVAudioTime)? {
        guard player.isPlaying, let node = player.lastRenderTime, node.isSampleTimeValid, let time = player.playerTime(forNodeTime: node) else { return nil }
        return (Double(time.sampleTime), node)
    }

    /// The sample that leaves the speakers now. The last rendered one is up to a render cycle old, and still
    /// has to pass the time-pitch unit and the output device (Bluetooth adds a lot).
    private func heardSample() -> Double? {
        guard let (sample, time) = rendered() else { return nil }
        let now = AVAudioTime.seconds(forHostTime: mach_absolute_time())
        let age = time.isHostTimeValid ? now - AVAudioTime.seconds(forHostTime: time.hostTime) : 0
        let latency = engine.outputNode.presentationLatency + timePitch.latency
        return sample + (min(age, 0.25) - latency) * Self.sampleRate * Double(rate)
    }
}
