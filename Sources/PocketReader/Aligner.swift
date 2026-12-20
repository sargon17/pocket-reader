import Foundation

enum AlignerError: LocalizedError {
    case library(String)
    case failed(String)
    var errorDescription: String? {
        switch self {
        case .library(let why): "Word timing library not found (\(why))"
        case .failed(let why): why
        }
    }
}

/// The audio.cpp library with the MMS forced aligner: given speech and its exact words, it returns
/// when each word starts and ends. Loaded with dlopen, like the speech engine. Every call runs on
/// one serial queue.
final class AlignerCore: @unchecked Sendable {
    private typealias Raw = UnsafeMutableRawPointer
    private typealias Text = UnsafePointer<CChar>
    private typealias ErrorFn = @convention(c) () -> Text?
    private typealias RegistryFn = @convention(c) (Text?, UnsafeMutablePointer<Raw?>) -> Int32
    private typealias ModelFn = @convention(c) (Raw?, Text?, Raw?, Raw?, UnsafeMutablePointer<Raw?>) -> Int32
    private typealias SessionFn = @convention(c) (Raw?, Text?, Text?, UnsafeRawPointer?, Raw?, UnsafeMutablePointer<Raw?>) -> Int32
    private typealias RunFn = @convention(c) (Raw?, Raw?, UnsafeMutablePointer<Raw?>) -> Int32
    private typealias RequestFn = @convention(c) () -> Raw?
    private typealias SetTextFn = @convention(c) (Raw?, Text?, Text?) -> Int32
    private typealias SetAudioFn = @convention(c) (Raw?, UnsafePointer<Float>?, Int, Int32, Int32) -> Int32
    private typealias CountFn = @convention(c) (Raw?) -> Int
    private typealias WordFn = @convention(c) (Raw?, Int, UnsafeMutablePointer<Text?>?, UnsafeMutablePointer<Int64>?,
                                               UnsafeMutablePointer<Int64>?, UnsafeMutablePointer<Float>?) -> Int32
    private typealias FreeFn = @convention(c) (Raw?) -> Void

    /// Same layout as `audiocpp_backend_config`.
    private struct Backend { var name: Text?; var device: Int32; var threads: Int32 }

    private let lastError: ErrorFn
    private let run: RunFn
    private let requestCreate: RequestFn
    private let setText: SetTextFn
    private let setOption: SetTextFn
    private let setAudio: SetAudioFn
    private let wordCount: CountFn
    private let word: WordFn
    private let requestFree, resultFree, sessionFree, modelFree, registryFree: FreeFn
    private var registry, model, session: Raw?
    private let queue = DispatchQueue(label: "dev.pocketreader.aligner", qos: .userInitiated)

    /// Blocks while the model loads: call it off the main actor. The first load on a Mac also
    /// compiles the GPU code, which takes several seconds.
    init(library: URL, modelFile: URL) throws {
        guard let lib = dlopen(library.path, RTLD_NOW) else {
            throw AlignerError.library(dlerror().map { String(cString: $0) } ?? "dlopen failed")
        }
        func symbol<T>(_ name: String, _: T.Type = T.self) throws -> T {
            guard let p = dlsym(lib, "audiocpp_" + name) else { throw AlignerError.library("no audiocpp_\(name)") }
            return unsafeBitCast(p, to: T.self)
        }
        let registryCreate: RegistryFn = try symbol("registry_create")
        let modelLoad: ModelFn = try symbol("model_load")
        let sessionCreate: SessionFn = try symbol("session_create")
        lastError = try symbol("last_error")
        run = try symbol("session_run")
        requestCreate = try symbol("request_create")
        setText = try symbol("request_set_text")
        setOption = try symbol("request_set_option")
        setAudio = try symbol("request_set_audio")
        wordCount = try symbol("result_word_count")
        word = try symbol("result_word")
        requestFree = try symbol("request_free")
        resultFree = try symbol("result_free")
        sessionFree = try symbol("session_free")
        modelFree = try symbol("model_free")
        registryFree = try symbol("registry_free")

        do {
            try check(registryCreate(nil, &registry))
            try check(modelLoad(registry, modelFile.path, nil, nil, &model))
            func open(_ backend: String) -> Int32 {
                backend.withCString { name in
                    withUnsafeBytes(of: Backend(name: name, device: 0, threads: 4)) {
                        sessionCreate(model, "align", "offline", $0.baseAddress, nil, &session)
                    }
                }
            }
            if open("metal") != 0 { try check(open("cpu")) }
        } catch {
            close()
            throw error
        }
    }

    /// `words` hold only a–z and apostrophes (see `WordTimeline.Token.spoken`). Returns one span per word, in seconds.
    func align(samples: [Float], words: [String], sampleRate: Double) async throws -> [ClosedRange<Double>] {
        try await withCheckedThrowingContinuation { done in
            queue.async { done.resume(with: Result { try self.alignNow(samples, words, sampleRate) }) }
        }
    }

    private func alignNow(_ samples: [Float], _ words: [String], _ sampleRate: Double) throws -> [ClosedRange<Double>] {
        guard let session, let request = requestCreate() else { throw AlignerError.failed("the aligner is closed") }
        defer { requestFree(request) }
        try check(setText(request, words.joined(separator: " "), "eng"))
        try check(setOption(request, "text_normalization", "pre_romanized"))
        try check(setAudio(request, samples, samples.count, Int32(sampleRate), 1))
        var result: Raw?
        try check(run(session, request, &result))
        defer { resultFree(result) }
        let count = wordCount(result)
        guard count == words.count else { throw AlignerError.failed("\(count) times for \(words.count) words") }
        return try (0..<count).map { i in
            var start: Int64 = 0, end: Int64 = 0
            try check(word(result, i, nil, &start, &end, nil))
            return Double(start) / sampleRate ... Double(max(start, end)) / sampleRate
        }
    }

    /// Frees the model. Needed before the process exits: the library aborts in its exit handler
    /// while GPU memory is still in use.
    func close() {
        queue.sync {
            if let session { sessionFree(session) }
            if let model { modelFree(model) }
            if let registry { registryFree(registry) }
            session = nil; model = nil; registry = nil
        }
    }

    private func check(_ status: Int32) throws {
        if status != 0 { throw AlignerError.failed(lastError().map { String(cString: $0) } ?? "error \(status)") }
    }
}

/// The optional word timing model: its download, and the aligner that uses it.
@MainActor
final class WordAligner: ObservableObject {
    enum Status: Equatable {
        case off
        case downloading(Double)
        case loading, ready
        case failed(String)
    }

    /// Meta MMS-300M forced aligner, quantized. CC BY-NC 4.0, so it is downloaded from its author's
    /// page and never shipped in the app (see THIRD_PARTY_NOTICES.md).
    nonisolated static let modelURL = URL(string: "https://huggingface.co/yashsingh1/mms-forced-aligner-gguf/resolve/27a009eb567352da0f88adc3e4c02184dd8fe9fe/mms-forced-aligner-q4_k.gguf")!
    static let modelBytes = 205_171_744
    static let modelSHA256 = "fe9fddf7040a98e3ed5d8792663556b1d35d58f82790917ed600367a6ec1e9c3"

    @Published private(set) var status: Status = .off
    @Published private(set) var isDownloaded = false

    private var core: AlignerCore?
    private var task: Task<Void, Never>?
    private var isLoading = false
    private let library: URL
    private let modelFile: URL

    init(library: URL = EnginePaths.bundled.library.deletingLastPathComponent().appendingPathComponent("libaudiocpp.dylib"),
         modelFile: URL = Settings.supportDirectory.appendingPathComponent("aligner/\(modelURL.lastPathComponent)")) {
        self.library = library
        self.modelFile = modelFile
        refresh()
    }

    /// Downloads the model if needed, then loads it. Safe to call again after a failure.
    func start() {
        guard core == nil, task == nil else { return }
        task = Task {
            do {
                if !isDownloaded { try await download() }
                try Task.checkCancellation()
                try await load()
            } catch {
                // Cancelled by the user, or a real failure.
                let cancelled = Task.isCancelled
                status = cancelled ? .off : .failed(error.localizedDescription)
                if !cancelled { Log.info("words: \(error.localizedDescription)") }
            }
            task = nil
        }
    }

    /// Stops a download and frees the model's memory.
    func stop() {
        task?.cancel()
        core?.close()
        core = nil
        status = .off
    }

    func deleteModel() {
        stop()
        try? FileManager.default.removeItem(at: modelFile)
        refresh()
        Log.info("words: deleted the timing model")
    }

    /// At app exit. A load in flight cannot be freed, so then the process ends without exit handlers.
    func shutdown() {
        stop()
        if isLoading { _exit(0) }
    }

    /// The times of `tokens` that have a `spoken` form, or nil when there is no aligner or it failed.
    func align(_ tokens: [WordTimeline.Token], samples: [Float], sampleRate: Double) async -> [ClosedRange<Double>]? {
        let words = tokens.map(\.spoken).filter { !$0.isEmpty }
        guard let core, !words.isEmpty else { return nil }
        do {
            return try await core.align(samples: samples, words: words, sampleRate: sampleRate)
        } catch {
            Log.info("words: alignment failed: \(error.localizedDescription)")
            return nil
        }
    }

    private func download() async throws {
        status = .downloading(0)
        Log.info("words: downloading the timing model")
        let updates = FileDownload.run(from: Self.modelURL, to: modelFile, bytes: Self.modelBytes, sha256: Self.modelSHA256)
        for try await fraction in updates where !Task.isCancelled { status = .downloading(fraction) }
        refresh()
    }

    private func load() async throws {
        status = .loading
        isLoading = true
        defer { isLoading = false }
        let started = Date()
        let library = library, modelFile = modelFile
        let loaded = try await Task.detached(priority: .userInitiated) {
            let core = try AlignerCore(library: library, modelFile: modelFile)
            // The first run prepares the GPU code (about a second), so do it before a reading needs it.
            _ = try? await core.align(samples: [Float](repeating: 0, count: 24_000), words: ["a"], sampleRate: 24_000)
            return core
        }.value
        if Task.isCancelled { loaded.close(); throw CancellationError() }
        core = loaded
        status = .ready
        Log.info(String(format: "words: aligner ready after %.2f s", Date().timeIntervalSince(started)))
    }

    private func refresh() {
        let size = (try? FileManager.default.attributesOfItem(atPath: modelFile.path))?[.size] as? Int
        isDownloaded = size == Self.modelBytes
    }
}

/// A large download with progress, checked by size and SHA-256 before it is put in place.
enum FileDownload {
    /// Yields 0…1 and finishes when `final` is ready. Cancelling the consumer cancels the download.
    static func run(from url: URL, to final: URL, bytes: Int, sha256: String) -> AsyncThrowingStream<Double, Error> {
        AsyncThrowingStream { out in
            let task = URLSession.shared.downloadTask(with: url) { temp, response, error in
                // `temp` is deleted when this handler returns.
                out.finish(throwing: Result {
                    if let error { throw error }
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        throw VoiceError.http(http.statusCode)
                    }
                    try VoiceDownloader.install(temp!, as: final, bytes: bytes, sha256: sha256)
                }.failure)
            }
            let progress = task.progress.observe(\.fractionCompleted) { p, _ in out.yield(p.fractionCompleted) }
            out.onTermination = { _ in progress.invalidate(); task.cancel() }
            task.resume()
        }
    }
}

private extension Result {
    var failure: Failure? { if case .failure(let e) = self { e } else { nil } }
}
