import AVFoundation
import Foundation

/// Reads text aloud: splits it into chunks, asks the server for each chunk in order,
/// and plays the streamed PCM through AVAudioPlayerNode → AVAudioUnitTimePitch.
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

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private var task: Task<Void, Never>?
    private var session = 0
    private var pendingBuffers = 0
    private var producerDone = false
    private var firstAudioLogged = false
    // Now-playing bookkeeping (view only, does not affect playback).
    private var chunkTexts: [String] = []
    private var chunkOffsets: [Int] = []
    private var totalChars = 0
    private var queued: [(chunk: Int, frames: Int)] = []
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

    func speak(_ text: String, voice: String, server: URL) {
        stop()
        let chunks = Chunker.chunks(text)
        guard !chunks.isEmpty else { return }
        session += 1
        let mySession = session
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
            for (i, chunk) in chunks.enumerated() {
                guard let self, !Task.isCancelled, self.session == mySession else { return }
                // Keep at most ~30 s of audio queued ahead of the playhead.
                while self.pendingBuffers > 120, !Task.isCancelled { try? await Task.sleep(nanoseconds: 100_000_000) }
                do {
                    try await self.stream(chunk, index: i, voice: voice, server: server, session: mySession, started: started)
                } catch is CancellationError {
                    return
                } catch {
                    if Task.isCancelled { return }
                    Log.info("speak: chunk \(i) failed: \(error)")
                }
            }
            guard let self, self.session == mySession else { return }
            self.producerDone = true
            self.finishIfDrained(mySession)
        }
    }

    private func stream(_ text: String, index: Int, voice: String, server: URL, session mySession: Int, started: Date) async throws {
        var req = URLRequest(url: server.appendingPathComponent("tts"))
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        let boundary = "pr-\(UUID().uuidString)"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        for (k, v) in [("text", text), ("voice_url", voice)] {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n".data(using: .utf8)!)
        }
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)
        req.httpBody = body

        let t0 = Date()
        var parser = WAVStreamParser()
        var pcm = Data()
        let flushBytes = 24_000 / 4 * 2 // 250 ms of 16-bit mono
        var total = 0
        for try await block in HTTPStream.stream(req) {
            try Task.checkCancellation()
            pcm.append(parser.feed([UInt8](block)))
            if pcm.count >= flushBytes {
                total += pcm.count
                schedule(pcm, chunk: index, session: mySession, started: started); pcm.removeAll()
            }
        }
        if !pcm.isEmpty { total += pcm.count; schedule(pcm, chunk: index, session: mySession, started: started) }
        Log.info(String(format: "speak: chunk %d done, %.2f s audio in %.2f s (%d chars)",
                        index, Double(total / 2) / 24_000, Date().timeIntervalSince(t0), text.count))
    }

    private func schedule(_ pcm: Data, chunk: Int, session mySession: Int, started: Date) {
        guard session == mySession, pcm.count >= 2 else { return }
        let frames = AVAudioFrameCount(pcm.count / 2)
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
        buf.frameLength = frames
        let out = buf.floatChannelData![0]
        pcm.withUnsafeBytes { raw in
            let s = raw.bindMemory(to: Int16.self)
            for i in 0..<Int(frames) { out[i] = Float(Int16(littleEndian: s[i])) / 32768 }
        }
        pendingBuffers += 1
        queued.append((chunk, Int(frames)))
        scheduledFrames[chunk, default: 0] += Int(frames)
        if queued.count == 1 { updateNowPlaying() }
        player.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.session == mySession else { return }
                self.pendingBuffers -= 1
                if !self.queued.isEmpty {
                    let done = self.queued.removeFirst()
                    self.playedFrames[done.chunk, default: 0] += done.frames
                    self.updateNowPlaying(lastChunk: done.chunk)
                }
                if self.pendingBuffers == 0, !self.producerDone, self.state == .speaking {
                    Log.info("speak: underrun (playback waits for the server)")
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
        guard session == mySession, producerDone, pendingBuffers == 0 else { return }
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
        pendingBuffers = 0
        queued = []
        if state != .idle { Log.info("speak: stopped") }
        state = .idle
    }
}

/// Strips the RIFF/WAVE header from a streamed WAV and returns raw 16-bit PCM.
/// pocket-tts writes a header with a placeholder size, so we look for the "data" chunk and
/// pass everything after it through.
struct WAVStreamParser {
    private var header = [UInt8]()
    private var inData = false
    private var oddByte: UInt8?

    mutating func feed(_ bytes: [UInt8]) -> Data {
        var payload: ArraySlice<UInt8>
        if inData {
            payload = bytes[...]
        } else {
            header.append(contentsOf: bytes)
            guard let start = Self.dataStart(header) else { return Data() }
            inData = true
            payload = header[start...]
            header = []
        }
        var out = Data()
        if let b = oddByte { out.append(b); oddByte = nil }
        out.append(contentsOf: payload)
        if out.count % 2 == 1 { oddByte = out.removeLast() }
        return out
    }

    /// Walks RIFF chunks from offset 12 and returns the offset of the first PCM byte.
    static func dataStart(_ h: [UInt8]) -> Int? {
        guard h.count >= 12 else { return nil }
        var i = 12
        while i + 8 <= h.count {
            let id = String(bytes: h[i..<i + 4], encoding: .ascii)
            let size = Int(h[i + 4]) | Int(h[i + 5]) << 8 | Int(h[i + 6]) << 16 | Int(h[i + 7]) << 24
            if id == "data" { return i + 8 }
            i += 8 + size
        }
        return nil
    }
}
