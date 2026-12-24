import Foundation
import os

/// Why the engine could not load or stream.
enum EngineError: LocalizedError, Equatable {
    case libraryMissing(String)
    case symbolMissing(String)
    case modelsMissing(String)
    case createFailed
    case notReady
    case startFailed
    case generationFailed

    var errorDescription: String? {
        switch self {
        case .libraryMissing(let why): "Engine library not found (\(why))"
        case .symbolMissing(let name): "Engine library is missing \(name)"
        case .modelsMissing(let path): "Engine models not found at \(path)"
        case .createFailed: "Engine could not load its models"
        case .notReady: "Engine is not ready"
        case .startFailed: "Engine could not start reading"
        case .generationFailed: "Engine stopped while generating speech"
        }
    }
}

/// Where the engine files live inside the app bundle (see scripts/build-app.sh).
struct EnginePaths {
    var library: URL
    var modelsDirectory: URL
    var voicesDirectory: URL
    var tokenizer: URL { modelsDirectory.appendingPathComponent("tokenizer.model") }

    static var bundled: EnginePaths {
        let resources = Bundle.main.resourceURL ?? Bundle.main.bundleURL
        let frameworks = Bundle.main.privateFrameworksURL ?? resources
        return EnginePaths(
            library: frameworks.appendingPathComponent("libpocket_tts.dylib"),
            modelsDirectory: resources.appendingPathComponent("Engine/models", isDirectory: true),
            voicesDirectory: resources.appendingPathComponent("Engine/voices", isDirectory: true))
    }
}

/// The PocketTTS.cpp library, loaded with dlopen so the package builds and tests without it.
/// One handle serves the whole app. Every engine call runs on one serial queue, so a stream
/// that was cancelled finishes (it ends after the read in flight) before the next one starts.
/// The handle is never destroyed: at app exit the process ends and the system frees it.
final class EngineCore: @unchecked Sendable {
    private typealias CreateFn = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?,
                                                 UnsafePointer<CChar>?, Float, Int32, Int32) -> UnsafeMutableRawPointer?
    private typealias StartFn = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> UnsafeMutableRawPointer?
    private typealias ReadFn = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeMutablePointer<Float>?>?,
                                               UnsafeMutablePointer<Int32>?) -> Int32
    private typealias VoidFn = @convention(c) (UnsafeMutableRawPointer?) -> Void
    private typealias FreeFn = @convention(c) (UnsafeMutablePointer<Float>?) -> Void

    private let streamStart: StartFn
    private let streamRead: ReadFn
    private let streamEnd: VoidFn
    private let freeAudio: FreeFn
    private let handle: UnsafeMutableRawPointer
    private let queue = DispatchQueue(label: "dev.pocketreader.engine", qos: .userInitiated)

    /// Blocks while the models load (seconds): call it off the main actor.
    init(paths: EnginePaths) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: paths.library.path) else { throw EngineError.libraryMissing(paths.library.path) }
        guard fm.fileExists(atPath: paths.tokenizer.path) else { throw EngineError.modelsMissing(paths.modelsDirectory.path) }
        guard let lib = dlopen(paths.library.path, RTLD_NOW) else {
            throw EngineError.libraryMissing(dlerror().map { String(cString: $0) } ?? "dlopen failed")
        }
        func symbol<T>(_ name: String, as _: T.Type) throws -> T {
            guard let p = dlsym(lib, name) else { throw EngineError.symbolMissing(name) }
            return unsafeBitCast(p, to: T.self)
        }
        let create = try symbol("ptt_create", as: CreateFn.self)
        streamStart = try symbol("ptt_stream_start", as: StartFn.self)
        streamRead = try symbol("ptt_stream_read", as: ReadFn.self)
        streamEnd = try symbol("ptt_stream_end", as: VoidFn.self)
        freeAudio = try symbol("ptt_free_audio", as: FreeFn.self)
        // "mixed": INT8 flow head and decoder (flow_lm_main has 8-bit block weights). Temperature 0.3 suits english_2026-10.
        guard let h = create(paths.modelsDirectory.path, paths.voicesDirectory.path, paths.tokenizer.path,
                             "mixed", 0.3, 1, 0) else { throw EngineError.createFailed }
        handle = h
    }

    /// Streams the audio of `text` as 24 kHz mono float32 blocks. Cancelling the consumer (or
    /// dropping the stream) stops the engine after the read in flight.
    func stream(text: String, voiceFile: String) -> AsyncThrowingStream<[Float], Error> {
        AsyncThrowingStream { continuation in
            let cancelled = OSAllocatedUnfairLock(initialState: false)
            continuation.onTermination = { _ in cancelled.withLock { $0 = true } }
            queue.async { self.run(text, voiceFile, continuation, cancelled) }
        }
    }

    private func run(_ text: String, _ voiceFile: String, _ out: AsyncThrowingStream<[Float], Error>.Continuation,
                     _ cancelled: OSAllocatedUnfairLock<Bool>) {
        guard !cancelled.withLock({ $0 }) else { out.finish(); return }
        guard let s = streamStart(handle, text, voiceFile) else { out.finish(throwing: EngineError.startFailed); return }
        defer { streamEnd(s) }
        do {
            try Self.drain(read: { streamRead(s, &$0, &$1) }, free: freeAudio,
                           cancelled: { cancelled.withLock { $0 } }, yield: { out.yield($0) })
            out.finish()
        } catch {
            out.finish(throwing: error)
        }
    }

    /// Reads chunks until the engine ends (0), fails (-1) or the consumer cancels. Every chunk the
    /// engine returns (1) is freed, even an empty one.
    static func drain(read: (inout UnsafeMutablePointer<Float>?, inout Int32) -> Int32,
                      free: (UnsafeMutablePointer<Float>?) -> Void,
                      cancelled: () -> Bool, yield: ([Float]) -> Void) throws {
        while !cancelled() {
            var samples: UnsafeMutablePointer<Float>?
            var count: Int32 = 0
            let rc = read(&samples, &count)
            if rc < 0 { throw EngineError.generationFailed }
            guard rc == 1 else { return }
            if let samples {
                defer { free(samples) }
                if count > 0 { yield(Array(UnsafeBufferPointer(start: samples, count: Int(count)))) }
            }
        }
    }
}

/// The engine as the UI sees it: loads once at launch and reports its status.
@MainActor
final class SpeechEngine: ObservableObject {
    enum Status: Equatable {
        case loading, ready, failed(String)
        var label: String {
            switch self {
            case .loading: "Loading engine…"
            case .ready: "Ready"
            case .failed(let message): "Error: \(message)"
            }
        }
    }

    @Published private(set) var status: Status = .loading
    private var core: EngineCore?
    /// Reads with the `.f32` files.
    var blue: BlueCore?
    private var loading: Task<Void, Never>?
    private let paths: EnginePaths

    init(paths: EnginePaths = .bundled) { self.paths = paths }

    /// Loads the engine in the background. Safe to call again after a failure.
    func start() {
        // A loaded engine that failed while speaking (status .failed) is kept: Retry clears the error.
        if core != nil { status = .ready; return }
        guard loading == nil else { return }
        status = .loading
        let paths = paths
        loading = Task {
            let started = Date()
            let result = await Task.detached(priority: .userInitiated) { Result { try EngineCore(paths: paths) } }.value
            switch result {
            case .success(let loaded):
                core = loaded
                status = .ready
                Log.info(String(format: "engine: ready after %.2f s", Date().timeIntervalSince(started)))
            case .failure(let error):
                status = .failed(error.localizedDescription)
                Log.info("engine: load failed: \(error.localizedDescription)")
            }
            loading = nil
        }
    }

    /// The file tells the engine: `.kv` is a Pocket TTS voice, `.f32` a Blue one.
    func stream(text: String, voiceFile: URL) -> AsyncThrowingStream<[Float], Error> {
        if voiceFile.pathExtension == "f32", let blue { return blue.stream(text: text, style: voiceFile) }
        guard let core else { return AsyncThrowingStream { $0.finish(throwing: EngineError.notReady) } }
        return core.stream(text: text, voiceFile: voiceFile.path)
    }

    /// Marks the engine failed when a stream died inside the engine, so the Retry banner shows.
    func noteStreamFailure(_ error: Error) {
        guard let error = error as? EngineError, error == .startFailed || error == .generationFailed else { return }
        status = .failed(error.localizedDescription)
        Log.info("engine: \(error.localizedDescription)")
    }
}
