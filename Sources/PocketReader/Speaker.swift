import AVFoundation
import Foundation
import ReaderCore

/// Reads text aloud: splits it into chunks, asks the engine for each chunk in order,
/// and plays the streamed samples through AVAudioPlayerNode → AVAudioUnitTimePitch.
/// The time-pitch unit changes speed and keeps the pitch, so speech stays clear at 1.5–2×.
@MainActor
final class Speaker: ObservableObject {
    enum State: Equatable { case idle, loading, speaking, paused }

    @Published private(set) var state: State = .idle
    @Published var speed: Float = Settings.speed {
        didSet { applySpeed(); Settings.speed = speed }
    }
    /// The chunk (sentence or passage) that is playing now, for the menu.
    @Published private(set) var currentText = ""
    /// 0…1 through the whole text, by characters of the chunks played so far.
    @Published private(set) var progress: Double = 0
    /// The voice id of the reading in progress (may differ from the selected one after a fallback).
    @Published private(set) var voice = ""
    /// Follows the spoken word for the word panel.
    let words = WordClock()
    /// Times the words of finished audio. Set while the word reader is on.
    var timing: AppleTiming? { willSet { timing?.cancel() } }
    /// Called with a message when a reading produced no audio because the engine failed.
    var onError: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private var task: Task<Void, Never>?
    private var session = 0
    private var producerDone = false
    private var firstAudioLogged = false
    // Now-playing bookkeeping (view only, does not affect playback).
    private struct Source { var voice: String; var voiceFile: URL; var tts: SpeechEngine }
    private var source: Source?
    private var chunkTexts: [String] = []
    private var chunkOffsets: [Int] = []
    private var totalChars = 0
    private var queued: [(chunk: Int, frames: Int)] = []
    private var pendingFrames: Int { queued.reduce(0) { $0 + $1.frames } }
    private var scheduledFrames: [Int: Int] = [:]
    private var playedFrames: [Int: Int] = [:]

    init() {
        engine.attach(player)
        engine.attach(timePitch)
        engine.connect(player, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        applySpeed()
        // Higher overlap gives smoother time-stretching of speech (default 8, range 3–32).
        timePitch.overlap = 16
        words.playhead = { [weak self] in self?.heardSample() }
    }

    var isActive: Bool { state != .idle }

    /// At 1.0× the time-pitch unit is bypassed, so normal speed is the raw model output.
    private func applySpeed() {
        timePitch.rate = speed
        timePitch.bypass = abs(speed - 1) < 0.001
    }

    func speak(_ text: String, voice: String, voiceFile: URL, tts: SpeechEngine) {
        let source = Source(voice: voice, voiceFile: voiceFile, tts: tts)
        self.source = source
        Log.info("speak: \(text.count) chars, voice=\(voice), speed=\(speed)")
        play(chunked(text), from: 0, source: source)
    }

    private func chunked(_ text: String) -> [String] {
        timing == nil ? Chunker.chunks(text) : Chunker.chunks(text, early: 160)
    }

    /// Reads again from the start of this sentence, or from the one before if this one just began.
    func backOneSentence() {
        guard isActive, let source, !chunkTexts.isEmpty else { return }
        let at = Chunker.sentenceBefore(chunkTexts, chunk: words.position.chunk, offset: words.position.offset)
        // Cut the chunk there. What came before stays in the list, so another "back" can reach it.
        let cut = chunkTexts[at.chunk]
        let before = chunkTexts[..<at.chunk] + (at.offset > 0 ? [cut.prefix(at.offset).trimmingCharacters(in: .whitespaces)] : [])
        Log.info("speak: back to chunk \(at.chunk), char \(at.offset)")
        play(before + chunked(String(cut.dropFirst(at.offset))) + chunkTexts[(at.chunk + 1)...], from: before.count, source: source)
    }

    /// Reads `chunks` from index `first` to the end.
    private func play(_ chunks: [String], from first: Int, source: Source) {
        stop()
        guard chunks.indices.contains(first) else { return }
        let (voice, voiceFile, tts) = (source.voice, source.voiceFile, source.tts)
        session += 1
        let mySession = session
        self.voice = voice
        state = .loading
        producerDone = false
        firstAudioLogged = false
        resetNowPlaying(chunks, first: first)
        do {
            if !engine.isRunning { try engine.start() }
        } catch {
            Log.info("speak: engine start failed \(error)")
            state = .idle
            return
        }
        player.play()
        let started = Date()
        task = Task { [weak self] in
            var firstError: Error?
            for (i, chunk) in chunks.enumerated().dropFirst(first) {
                guard let self, !Task.isCancelled, self.session == mySession else { return }
                // Keep at most ~30 s of audio queued ahead of the playhead.
                while self.pendingFrames > 30 * 24_000, !Task.isCancelled { try? await Task.sleep(nanoseconds: 100_000_000) }
                do {
                    try await self.stream(chunk, index: i, voiceFile: voiceFile, tts: tts, session: mySession, started: started)
                } catch is CancellationError {
                    return
                } catch {
                    if Task.isCancelled { return }
                    Log.info("speak: chunk \(i) failed: \(error)")
                    tts.noteStreamFailure(error)
                    firstError = firstError ?? error
                }
            }
            guard let self, self.session == mySession else { return }
            if let firstError, self.scheduledFrames.isEmpty {
                self.onError?("Could not read aloud: \(firstError.localizedDescription)")
            }
            self.producerDone = true
            self.finishIfDrained(mySession)
        }
    }

    private func stream(_ text: String, index: Int, voiceFile: URL, tts: SpeechEngine, session mySession: Int, started: Date) async throws {
        let t0 = Date()
        var samples = [Float]()
        var spoken = [Float]() // the whole chunk, for the aligner
        var total = 0
        let flushFrames = 24_000 / 4 // 250 ms: a block this long is queued, so playback does not start dry
        for try await block in tts.stream(text: text, voiceFile: voiceFile) {
            try Task.checkCancellation()
            samples.append(contentsOf: block)
            if timing != nil { spoken.append(contentsOf: block) }
            if samples.count >= flushFrames {
                total += samples.count
                schedule(samples, chunk: index, session: mySession, started: started)
                samples.removeAll(keepingCapacity: true)
            }
        }
        try Task.checkCancellation()
        if !samples.isEmpty { total += samples.count; schedule(samples, chunk: index, session: mySession, started: started) }
        Log.info(String(format: "speak: chunk %d done, %.2f s audio in %.2f s (%d chars)",
                        index, Double(total) / 24_000, Date().timeIntervalSince(t0), text.count))
        words.setTimes(chunk: index, spans: [], duration: Double(total) / 24_000)
        if spoken.count == total { alignWords(of: text, index: index, samples: spoken, session: mySession) }
    }

    /// Replaces the estimated word times of a chunk by measured ones. Runs beside the next chunk's generation.
    private func alignWords(of text: String, index: Int, samples: [Float], session mySession: Int) {
        guard let timing, !samples.isEmpty else { return }
        let tokens = WordTimeline.tokens(text).map { Token(text: $0.text, offset: $0.offset, length: $0.text.utf16.count) }
        let pauses = Silences.find(samples)
        let duration = Double(samples.count) / 24_000
        words.update(chunk: index, starts: WordTimes.starts(tokens, duration: duration, pauses: pauses))
        timing.refine(tokens, samples: samples, pauses: pauses) { [weak self] starts in
            guard let self, self.session == mySession else { return }
            self.words.update(chunk: index, starts: starts)
            Log.info("words: Apple timing applied to \(starts.count) words")
        }
    }

    /// The player's own clock: how many samples it has rendered, or nil when it does not play.
    private func renderedSample() -> (sample: Double, at: AVAudioTime)? {
        guard player.isPlaying, let node = player.lastRenderTime, node.isSampleTimeValid,
              let time = player.playerTime(forNodeTime: node) else { return nil }
        return (Double(time.sampleTime), node)
    }

    /// The sample that leaves the speakers now. The last rendered one is up to a render cycle old, and
    /// still has to pass the time-pitch unit (about 85 ms, also when bypassed) and the output device
    /// (Bluetooth adds a lot).
    private func heardSample() -> Double? {
        guard let (sample, time) = renderedSample() else { return nil }
        let now = AVAudioTime.seconds(forHostTime: mach_absolute_time())
        let age = time.isHostTimeValid ? now - AVAudioTime.seconds(forHostTime: time.hostTime) : 0
        let latency = engine.outputNode.presentationLatency + timePitch.latency
        return sample + (min(age, 0.25) - latency) * 24_000 * Double(speed)
    }

    private func schedule(_ samples: [Float], chunk: Int, session mySession: Int, started: Date) {
        guard session == mySession, !samples.isEmpty else { return }
        let frames = AVAudioFrameCount(samples.count)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
        buf.frameLength = frames
        buf.floatChannelData![0].update(from: samples, count: samples.count)
        queued.append((chunk, Int(frames)))
        scheduledFrames[chunk, default: 0] += Int(frames)
        words.scheduled(chunk: chunk, frames: Int(frames), now: renderedSample()?.sample ?? 0)
        if queued.count == 1 { updateNowPlaying() }
        player.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.session == mySession else { return }
                if !self.queued.isEmpty {
                    let done = self.queued.removeFirst()
                    self.playedFrames[done.chunk, default: 0] += done.frames
                    self.updateNowPlaying(lastChunk: done.chunk)
                }
                if self.queued.isEmpty, !self.producerDone, self.state == .speaking {
                    Log.info("speak: underrun (playback waits for the engine)")
                }
                self.finishIfDrained(mySession)
            }
        }
        if !firstAudioLogged {
            firstAudioLogged = true
            Log.info(String(format: "speak: first audio after %.2f s", Date().timeIntervalSince(started)))
        }
        if state == .loading { state = .speaking }
    }

    private func resetNowPlaying(_ chunks: [String], first: Int) {
        chunkTexts = chunks
        words.begin(chunks, at: first)
        var offset = 0
        chunkOffsets = chunks.map { c in defer { offset += c.count }; return offset }
        totalChars = max(offset, 1)
        queued = []; scheduledFrames = [:]; playedFrames = [:]
        currentText = chunks[first]
        progress = Double(chunkOffsets[first]) / Double(totalChars)
    }

    /// The buffer at the head of the queue is the one playing; progress is measured in characters.
    private func updateNowPlaying(lastChunk: Int? = nil) {
        guard let chunk = queued.first?.chunk ?? lastChunk, chunk < chunkTexts.count else { return }
        let played = Double(playedFrames[chunk] ?? 0) / Double(max(scheduledFrames[chunk] ?? 1, 1))
        let chars = Double(chunkOffsets[chunk]) + Double(chunkTexts[chunk].count) * played
        if currentText != chunkTexts[chunk] { currentText = chunkTexts[chunk] }
        progress = min(chars / Double(totalChars), 1)
    }

    private func finishIfDrained(_ mySession: Int) {
        guard session == mySession, producerDone, queued.isEmpty else { return }
        Log.info("speak: finished")
        player.stop()
        words.end()
        state = .idle
    }

    func togglePause() {
        switch state {
        case .speaking, .loading:
            player.pause(); state = .paused
            Log.info("speak: paused")
        case .paused:
            player.play(); state = .speaking
            Log.info("speak: resumed")
        case .idle: break
        }
    }

    func stop() {
        guard state != .idle || task != nil else { return }
        session += 1
        timing?.cancel()
        task?.cancel(); task = nil
        player.stop()
        words.end()
        queued = []
        if state != .idle { Log.info("speak: stopped") }
        state = .idle
    }
}
