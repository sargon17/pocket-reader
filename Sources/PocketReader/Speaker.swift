import AVFoundation
import Foundation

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
    }

    var isActive: Bool { state != .idle }

    /// At 1.0× the time-pitch unit is bypassed, so normal speed is the raw model output.
    private func applySpeed() {
        timePitch.rate = speed
        timePitch.bypass = abs(speed - 1) < 0.001
    }

    func speak(_ text: String, voice: String, voiceFile: URL, tts: SpeechEngine) {
        stop()
        let chunks = Chunker.chunks(text)
        guard !chunks.isEmpty else { return }
        session += 1
        let mySession = session
        self.voice = voice
        state = .loading
        producerDone = false
        firstAudioLogged = false
        resetNowPlaying(chunks)
        Log.info("speak: \(text.count) chars, \(chunks.count) chunks, voice=\(voice), speed=\(speed)")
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
            for (i, chunk) in chunks.enumerated() {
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
        var total = 0
        let flushFrames = 24_000 / 4 // 250 ms: a block this long is queued, so playback does not start dry
        for try await block in tts.stream(text: text, voiceFile: voiceFile) {
            try Task.checkCancellation()
            samples.append(contentsOf: block)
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
    }

    private func schedule(_ samples: [Float], chunk: Int, session mySession: Int, started: Date) {
        guard session == mySession, !samples.isEmpty else { return }
        let frames = AVAudioFrameCount(samples.count)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
        buf.frameLength = frames
        buf.floatChannelData![0].update(from: samples, count: samples.count)
        queued.append((chunk, Int(frames)))
        scheduledFrames[chunk, default: 0] += Int(frames)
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

    private func resetNowPlaying(_ chunks: [String]) {
        chunkTexts = chunks
        var offset = 0
        chunkOffsets = chunks.map { c in defer { offset += c.count }; return offset }
        totalChars = max(offset, 1)
        queued = []; scheduledFrames = [:]; playedFrames = [:]
        currentText = chunks.first ?? ""
        progress = 0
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
        task?.cancel(); task = nil
        player.stop()
        queued = []
        if state != .idle { Log.info("speak: stopped") }
        state = .idle
    }
}
