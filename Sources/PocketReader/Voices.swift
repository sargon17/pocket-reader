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

    /// A plain `name.kv` file name: no path parts, so a catalogue cannot write outside the voices folder.
    var hasSafeFileName: Bool { file.range(of: #"^[A-Za-z0-9_-]+\.kv$"#, options: .regularExpression) != nil }

    /// Why the entry cannot be used, or nil. Downloadable voices need a size and a SHA-256.
    var problem: String? {
        if !hasSafeFileName { return "unsafe file name \"\(file)\"" }
        if bundled == true { return nil }
        if bytes <= 0 { return "no size" }
        if sha256.count != 64 || !sha256.allSatisfy(\.isHexDigit) { return "bad sha256" }
        return nil
    }
}

enum VoiceCatalog {
    /// Always listed, even when voices.json is missing: it ships in the app bundle.
    static let fallback = VoiceInfo(id: Settings.defaultVoice, name: "Michael", file: "\(Settings.defaultVoice).kv",
                                    sha256: "", bytes: 0, license: nil, source: nil, bundled: true)

    /// Reads `[entry, …]`. A bad entry is skipped with a log line, not fatal.
    /// michael is added in front when the file does not list it.
    static func decode(_ data: Data) throws -> [VoiceInfo] {
        struct Lossy: Decodable {
            let value: VoiceInfo?
            init(from decoder: Decoder) throws { value = try? VoiceInfo(from: decoder) }
        }
        var seen = Set<String>()
        var voices = [VoiceInfo]()
        for (index, entry) in try JSONDecoder().decode([Lossy].self, from: data).enumerated() {
            guard let voice = entry.value else { Log.info("voices: skipped entry \(index): unreadable"); continue }
            if let problem = voice.problem { Log.info("voices: skipped \(voice.id): \(problem)"); continue }
            guard seen.insert(voice.id).inserted else { Log.info("voices: skipped \(voice.id): duplicate id"); continue }
            voices.append(voice)
        }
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
    case invalidFileName(String)
    case unsupportedURL(String)
    case http(Int)
    case sizeMismatch(expected: Int, actual: Int)
    case checksumMismatch

    var errorDescription: String? {
        switch self {
        case .invalidFileName(let name): "Unsafe voice file name \"\(name)\""
        case .unsupportedURL(let scheme): "Voices download over https only (not \(scheme))"
        case .http(let code): "The voice server answered HTTP \(code)"
        case .sizeMismatch(let expected, let actual): "Wrong size (\(actual) bytes, expected \(expected))"
        case .checksumMismatch: "The file does not match its checksum"
        }
    }
}

/// Downloads a voice to a temporary file, checks size and SHA-256, then moves it into place.
enum VoiceDownloader {
    static func download(_ voice: VoiceInfo, from base: URL, to directory: URL) async throws -> URL {
        // Check everything before touching the disk: the name comes from a catalogue, the URL from a setting.
        guard voice.hasSafeFileName else { throw VoiceError.invalidFileName(voice.file) }
        let final = directory.appendingPathComponent(voice.file)
        guard final.standardizedFileURL.deletingLastPathComponent().path == directory.standardizedFileURL.path else {
            throw VoiceError.invalidFileName(voice.file)
        }
        let scheme = base.scheme?.lowercased() ?? ""
        guard scheme == "https" || scheme == "file" else { throw VoiceError.unsupportedURL(scheme) }

        let fm = FileManager.default
        let (temp, response) = try await URLSession.shared.download(from: base.appendingPathComponent(voice.file))
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            try? fm.removeItem(at: temp)
            throw VoiceError.http(http.statusCode)
        }
        try install(temp, as: final, bytes: voice.bytes, sha256: voice.sha256)
        return final
    }

    /// Moves a downloaded file next to its final place, checks it there, then puts it in place.
    static func install(_ temp: URL, as final: URL, bytes: Int, sha256: String) throws {
        let fm = FileManager.default
        let directory = final.deletingLastPathComponent()
        let staged = directory.appendingPathComponent(".\(final.lastPathComponent).\(UUID().uuidString).part")
        defer { try? fm.removeItem(at: staged); try? fm.removeItem(at: temp) }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try fm.moveItem(at: temp, to: staged)
        try verify(staged, bytes: bytes, sha256: sha256)
        if fm.fileExists(atPath: final.path) {
            _ = try fm.replaceItemAt(final, withItemAt: staged)
        } else {
            try fm.moveItem(at: staged, to: final)
        }
    }

    static func verify(_ file: URL, bytes: Int, sha256: String) throws {
        let size = (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
        if size != bytes { throw VoiceError.sizeMismatch(expected: bytes, actual: size) }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let block = try handle.read(upToCount: 1 << 20), !block.isEmpty { hasher.update(data: block) }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == sha256.lowercased() else { throw VoiceError.checksumMismatch }
    }
}

/// Which voices the app can use now, and the downloads that add more.
@MainActor
final class VoiceStore: ObservableObject {
    enum Availability: Equatable {
        case bundled, downloaded
        case remote(bytes: Int)
        case downloading
        case failed(String)
    }
    private enum Installed { case bundled(URL), downloaded(URL) }
    private enum Transfer { case downloading, failed(String) }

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
        case .downloading: return .downloading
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
        transfers[id] = .downloading
        Log.info("voices: downloading \(id)")
        let base = baseURL(), directory = downloadDirectory
        tasks[id] = Task { [weak self] in
            do {
                let url = try await VoiceDownloader.download(voice, from: base, to: directory)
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

    private func refresh() {
        let fm = FileManager.default
        for voice in voices {
            if let dir = bundledDirectory, fm.fileExists(atPath: dir.appendingPathComponent(voice.file).path) {
                installed[voice.id] = .bundled(dir.appendingPathComponent(voice.file))
            } else {
                // A half-written or foreign file is not an installed voice: the size must match.
                let url = downloadDirectory.appendingPathComponent(voice.file)
                let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int
                if size == voice.bytes { installed[voice.id] = .downloaded(url) }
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
