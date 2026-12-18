import CryptoKit
import Foundation

/// One entry of Resources/voices.json.
struct VoiceInfo: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var file: String
    var sha256: String
    var bytes: Int
    var license: String?
    var source: String?
    var bundled: Bool?

    /// A file name only: no path parts, so a catalogue cannot write outside the voices folder.
    var hasSafeFileName: Bool {
        !file.isEmpty && !file.hasPrefix(".") && !file.contains("/") && !file.contains("\\")
    }
}

enum VoiceCatalog {
    /// Always listed, even when voices.json is missing: it ships in the app bundle.
    static let fallback = VoiceInfo(id: Settings.defaultVoice, name: "Michael", file: "\(Settings.defaultVoice).kv",
                                    sha256: "", bytes: 0, license: nil, source: nil, bundled: true)

    /// Reads `[entry, …]` or `{"voices": [entry, …]}`. A bad entry is skipped, not fatal.
    /// michael is added in front when the file does not list it.
    static func decode(_ data: Data) throws -> [VoiceInfo] {
        struct Lossy: Decodable {
            let value: VoiceInfo?
            init(from decoder: Decoder) throws { value = try? VoiceInfo(from: decoder) }
        }
        struct Wrapped: Decodable { let voices: [Lossy] }
        let decoder = JSONDecoder()
        let lossy: [Lossy]
        if let list = try? decoder.decode([Lossy].self, from: data) {
            lossy = list
        } else {
            lossy = try decoder.decode(Wrapped.self, from: data).voices
        }
        var seen = Set<String>()
        var voices = lossy.compactMap(\.value).filter { $0.hasSafeFileName && seen.insert($0.id).inserted }
        if !voices.contains(where: { $0.id == fallback.id }) { voices.insert(fallback, at: 0) }
        return voices
    }

    static func loadBundled() -> [VoiceInfo] {
        guard let url = Bundle.main.url(forResource: "voices", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [fallback] }
        do { return try decode(data) } catch {
            Log.info("voices: catalogue unreadable: \(error)")
            return [fallback]
        }
    }
}

enum VoiceError: LocalizedError, Equatable {
    case http(Int)
    case sizeMismatch(expected: Int, actual: Int)
    case checksumMismatch

    var errorDescription: String? {
        switch self {
        case .http(let code): "The voice server answered HTTP \(code)"
        case .sizeMismatch(let expected, let actual): "Wrong size (\(actual) bytes, expected \(expected))"
        case .checksumMismatch: "The file does not match its checksum"
        }
    }
}

/// Downloads a voice to a temporary file, checks size and SHA-256, then moves it into place.
enum VoiceDownloader {
    static func download(_ voice: VoiceInfo, from base: URL, to directory: URL,
                         progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let staged = directory.appendingPathComponent(".\(voice.file).\(UUID().uuidString).part")
        defer { try? fm.removeItem(at: staged) }
        try await fetch(base.appendingPathComponent(voice.file), to: staged, progress: progress)
        try verify(staged, bytes: voice.bytes, sha256: voice.sha256)
        let final = directory.appendingPathComponent(voice.file)
        if fm.fileExists(atPath: final.path) {
            _ = try fm.replaceItemAt(final, withItemAt: staged)
        } else {
            try fm.moveItem(at: staged, to: final)
        }
        return final
    }

    static func verify(_ file: URL, bytes: Int, sha256: String) throws {
        let size = (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
        if bytes > 0, size != bytes { throw VoiceError.sizeMismatch(expected: bytes, actual: size) }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let block = try handle.read(upToCount: 1 << 20), !block.isEmpty { hasher.update(data: block) }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == sha256.lowercased() else { throw VoiceError.checksumMismatch }
    }

    private final class TaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionDownloadTask?
        private var cancelled = false
        var observation: NSKeyValueObservation?
        func set(_ t: URLSessionDownloadTask) {
            lock.lock(); defer { lock.unlock() }
            task = t
            if cancelled { t.cancel() }
        }
        func cancel() {
            lock.lock(); defer { lock.unlock() }
            cancelled = true
            task?.cancel()
        }
    }

    private static func fetch(_ url: URL, to destination: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let box = TaskBox()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let task = URLSession.shared.downloadTask(with: url) { temp, response, error in
                    box.observation = nil
                    if let error { continuation.resume(throwing: error); return }
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        continuation.resume(throwing: VoiceError.http(http.statusCode)); return
                    }
                    guard let temp else { continuation.resume(throwing: URLError(.badServerResponse)); return }
                    do {
                        try FileManager.default.moveItem(at: temp, to: destination)
                        continuation.resume()
                    } catch { continuation.resume(throwing: error) }
                }
                box.observation = task.progress.observe(\.fractionCompleted) { p, _ in progress(p.fractionCompleted) }
                box.set(task)
                task.resume()
            }
        } onCancel: { box.cancel() }
    }
}

/// Which voices the app can use now, and the downloads that add more.
@MainActor
final class VoiceStore: ObservableObject {
    enum Availability: Equatable {
        case bundled, downloaded
        case remote(bytes: Int)
        case downloading(Double)
        case failed(String)
    }
    private enum Installed { case bundled(URL), downloaded(URL) }
    private enum Transfer { case downloading(Double), failed(String) }

    @Published private(set) var voices: [VoiceInfo]
    @Published private var installed: [String: Installed] = [:]
    @Published private var transfers: [String: Transfer] = [:]
    /// Called with a message when a download fails.
    var onError: ((String) -> Void)?

    private let bundledDirectory: URL?
    private let downloadDirectory: URL
    private let baseURL: () -> URL
    private var tasks: [String: Task<Void, Never>] = [:]

    init(voices: [VoiceInfo] = VoiceCatalog.loadBundled(),
         bundledDirectory: URL? = EnginePaths.bundled.voicesDirectory,
         downloadDirectory: URL = Settings.voicesDirectory,
         baseURL: @escaping () -> URL = { Settings.voiceBaseURL }) {
        self.voices = voices
        self.bundledDirectory = bundledDirectory
        self.downloadDirectory = downloadDirectory
        self.baseURL = baseURL
        removeStaleParts()
        refresh()
    }

    func name(of id: String) -> String { voices.first { $0.id == id }?.name ?? Settings.displayName(forVoice: id) }

    func availability(of voice: VoiceInfo) -> Availability {
        switch transfers[voice.id] {
        case .downloading(let p): return .downloading(p)
        case .failed(let message): return .failed(message)
        case nil: break
        }
        switch installed[voice.id] {
        case .bundled: return .bundled
        case .downloaded: return .downloaded
        case nil: return .remote(bytes: voice.bytes)
        }
    }

    /// The .kv file to give the engine, or nil if the voice is not on this Mac.
    func fileURL(for id: String) -> URL? {
        switch installed[id] {
        case .bundled(let url), .downloaded(let url): url
        case nil: nil
        }
    }

    var isDownloading: Bool { !tasks.isEmpty }
    var downloading: [VoiceInfo] { voices.filter { tasks[$0.id] != nil } }
    var downloaded: [VoiceInfo] { voices.filter { if case .downloaded = installed[$0.id] { true } else { false } } }

    func download(_ id: String) {
        guard let voice = voices.first(where: { $0.id == id }), installed[id] == nil, tasks[id] == nil else { return }
        transfers[id] = .downloading(0)
        Log.info("voices: downloading \(id)")
        let base = baseURL(), directory = downloadDirectory
        tasks[id] = Task { [weak self] in
            do {
                let url = try await VoiceDownloader.download(voice, from: base, to: directory) { fraction in
                    Task { @MainActor in self?.setProgress(id, fraction) }
                }
                self?.installed[id] = .downloaded(url)
                self?.transfers[id] = nil
                Log.info("voices: downloaded \(id)")
            } catch is CancellationError {
                self?.transfers[id] = nil
            } catch let error as URLError where error.code == .cancelled {
                self?.transfers[id] = nil
            } catch {
                self?.transfers[id] = .failed(error.localizedDescription)
                Log.info("voices: download of \(id) failed: \(error.localizedDescription)")
                self?.onError?("Could not download \(voice.name): \(error.localizedDescription)")
            }
            self?.tasks[id] = nil
        }
    }

    func cancelDownload(_ id: String) { tasks[id]?.cancel() }

    /// Removes a downloaded voice. The bundled voice stays.
    func delete(_ id: String) {
        guard case .downloaded(let url) = installed[id] else { return }
        try? FileManager.default.removeItem(at: url)
        installed[id] = nil
        transfers[id] = nil
        Log.info("voices: deleted \(id)")
    }

    private func setProgress(_ id: String, _ fraction: Double) {
        if case .downloading = transfers[id] { transfers[id] = .downloading(fraction) }
    }

    private func refresh() {
        let fm = FileManager.default
        for voice in voices {
            if let dir = bundledDirectory, fm.fileExists(atPath: dir.appendingPathComponent(voice.file).path) {
                installed[voice.id] = .bundled(dir.appendingPathComponent(voice.file))
            } else if fm.fileExists(atPath: downloadDirectory.appendingPathComponent(voice.file).path) {
                installed[voice.id] = .downloaded(downloadDirectory.appendingPathComponent(voice.file))
            }
        }
    }

    /// A crash during a download leaves a ".part" file behind.
    private func removeStaleParts() {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: downloadDirectory.path)) ?? [] where name.hasSuffix(".part") {
            try? fm.removeItem(at: downloadDirectory.appendingPathComponent(name))
        }
    }
}
