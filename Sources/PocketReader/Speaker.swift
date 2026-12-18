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

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
    private var task: Task<Void, Never>?
    private var session = 0
    private var pendingBuffers = 0
    private var producerDone = false
    private var firstAudioLogged = false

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
        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw NSError(domain: "PocketReader", code: (resp as? HTTPURLResponse)?.statusCode ?? -1,
                          userInfo: [NSLocalizedDescriptionKey: "TTS HTTP error"])
        }
        var parser = WAVStreamParser()
        var pcm = Data()
        let flushBytes = 24_000 / 4 * 2 // 250 ms of 16-bit mono
        var total = 0
        var chunkBuf = [UInt8]()
        chunkBuf.reserveCapacity(4096)
        for try await byte in bytes {
            chunkBuf.append(byte)
            if chunkBuf.count < 4096 { continue }
            pcm.append(parser.feed(chunkBuf)); chunkBuf.removeAll(keepingCapacity: true)
            if pcm.count >= flushBytes {
                total += pcm.count
                schedule(pcm, session: mySession, started: started); pcm.removeAll()
            }
        }
        pcm.append(parser.feed(chunkBuf))
        if !pcm.isEmpty { total += pcm.count; schedule(pcm, session: mySession, started: started) }
        Log.info(String(format: "speak: chunk %d done, %.2f s audio in %.2f s (%d chars)",
                        index, Double(total / 2) / 24_000, Date().timeIntervalSince(t0), text.count))
    }

    private func schedule(_ pcm: Data, session mySession: Int, started: Date) {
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
        player.scheduleBuffer(buf, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.session == mySession else { return }
                self.pendingBuffers -= 1
                self.finishIfDrained(mySession)
            }
        }
        if !firstAudioLogged {
            firstAudioLogged = true
            Log.info(String(format: "speak: first audio after %.2f s", Date().timeIntervalSince(started)))
        }
        if state == .loading { state = .speaking }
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
