import AVFoundation
import Foundation
import os
import ReaderCore

/// A file of the Blue pack: the models, the English front end, and a style for each voice.
struct BlueFile: Equatable, Sendable {
    var name: String
    var bytes: Int
    var sha256: String
}

/// The Blue voices: 15 English AI voices that share one download (third_party/Blue).
enum Blue {
    static let files: [BlueFile] = [
        BlueFile(name: "vector_estimator.onnx", bytes: 44_162_076,
                 sha256: "d790301df7b955b2cbaac7c10980c05aecdf8188eab0927c86ddf38580b4a17b"),
        BlueFile(name: "vocoder.onnx", bytes: 27_509_755,
                 sha256: "51a9d6f25968fae8bdae38fc8ce30771dbabbfa9f821b8565ed0532d19a22481"),
        BlueFile(name: "text_encoder.onnx", bytes: 7_726_804,
                 sha256: "815c9fc7e7b25313bd20dba6af22470276f513b218c93bc7d6642573505d753d"),
        BlueFile(name: "duration_predictor_style.onnx", bytes: 1_524_267,
                 sha256: "46197a2c10f06e151adc6dd109082889e6aaf903c46ce25d798eebaa7b07e313"),
        BlueFile(name: "en.lex", bytes: 2_759_393,
                 sha256: "713aaed9ce1891e111eab2d213df560f043947b9268c6411b26a8c756ea99d32"),
        BlueFile(name: "en.g2p", bytes: 1_780_155,
                 sha256: "2f638c5358a2a90075a575024d747931d1d92160e18ce0f9ed7176894a366808"),
        BlueFile(name: "vocab.json", bytes: 3_382,
                 sha256: "9cf96e595f62ea8a36d3be6724b06fb821614c2938d0724852d1a25feff5bad5")
    ] + styles.map { BlueFile(name: $0.voice + ".f32", bytes: styleBytes, sha256: $0.sha256) }

    /// In the order of the menus.
    private static let styles: [(voice: String, sha256: String)] = [
        ("michael", "61bca97f4f0b5f729f34b2ed10448b7c35bcf64faa86dbbbc3c6d39cde1507de"),
        ("adam", "365c781d8da6b67279f30d71ab1209471248e9452781a5ef01f7d437100256d4"),
        ("daniel", "2fe6e219c8c209509231babe84fdfcac8fc43212ca55ffacd31f3ad81b775970"),
        ("david", "683d89adfe9f55a1594d57305e338da70945ed6ad0bf299a40d50b74cdaebf9e"),
        ("jonathan", "9e93c6ccd742cff9be5da66ce0f81f637767556e139fcb4dcd6fd9e9d5bbcc3a"),
        ("ethan", "1a96be49998666bfde4c8162da86b534669d47de2282a0f3288bc4b1c1214e68"),
        ("ariel", "5ec1b5b67c4ccf026d3f5e778317e29816aff0d8379bc914896054cc14c2e75d"),
        ("maya", "09e63bac2dc9a5fc7d1f791310d1dfd47471c68707c166af97970b1cd5f2c552"),
        ("noa", "41e427a634daef30b5b458550350a0409b7e0111265159b57e6aeb49dfced29c"),
        ("lily", "eb1a692c8e333cb1531754bce9f9c1606cae87c8daf557aa8a286e3b06688fec"),
        ("tamar", "5bb0b49704baa8a523bbcacd993524149aca27f51ae0ba677eebdc685a9045c1"),
        ("shira", "43e993430c653d88e7ebb1c93ceba22cd0bb82d55dfffedc9264e1f10e177ef3"),
        ("yael", "084b158b21ef3d70cd307630edec0b99058ade2a1cb9fbec1c5379d63c6b5286"),
        ("emma", "773bd513002dc7702864d7fa516847ce2fc5bdefa2addf44206352dfdf214e7b"),
        ("sara", "c9f7513fbfd100f79b7609cb1cfabb44bf0e6e31ad5398958011d2ccee03d385")
    ]
    /// 50 × 256 numbers for the text, 8 × 16 for the length, and the pace.
    static let styleCount = 12_929
    private static let styleBytes = styleCount * 4

    static let release = URL(string: "https://github.com/sargon17/pocket-reader/releases/download/voice-blue-v3-en_2026-12/")!
    static let bytes = files.reduce(0) { $0 + $1.bytes }
    static var size: String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }

    /// "blue.michael". The plain ids are the Pocket TTS voices.
    static let voices = styles.map { "blue." + $0.voice }
    static func isBlue(_ id: String) -> Bool { voices.contains(id) }
    /// "Michael" in a list of Blue voices, "Blue Michael" elsewhere.
    static func shortName(_ id: String) -> String { id.dropFirst(5).capitalized }
    static func name(_ id: String) -> String { "Blue " + shortName(id) }
}

enum BlueError: LocalizedError, Equatable {
    case library(String)
    case notLoaded
    case stopped

    var errorDescription: String? {
        switch self {
        case .library(let why): "Blue library not found (\(why))"
        case .notLoaded: "The Blue voice could not load"
        case .stopped: "The Blue voice stopped working"
        }
    }
}

/// libpocket_blue.dylib (scripts/build-blue.sh), loaded with dlopen like the speech engine. Every call runs on one
/// serial queue. The models load at the first use and stay until the app quits.
final class BlueCore: @unchecked Sendable {
    private typealias PrepareFn = @convention(c) (UnsafePointer<CChar>) -> Bool
    private typealias TokensFn = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafeMutablePointer<Int64>, Int) -> Int
    private typealias CancelledFn = @convention(c) (UnsafeMutableRawPointer?) -> Bool
    private typealias RenderFn = @convention(c) (UnsafePointer<CChar>, UnsafePointer<Int64>, Int, UnsafePointer<Float>,
                                                 UnsafeMutablePointer<UnsafeMutablePointer<Float>?>, CancelledFn,
                                                 UnsafeMutableRawPointer?) -> Int32
    private struct Library { var prepare: PrepareFn; var tokens: TokensFn; var render: RenderFn }
    private final class Flag: Sendable {
        private let value = OSAllocatedUnfairLock(initialState: false)
        var isSet: Bool { value.withLock { $0 } }
        func set() { value.withLock { $0 = true } }
    }

    private let path: URL
    private let folder: URL
    private let queue = DispatchQueue(label: "dev.pocketreader.blue", qos: .userInitiated)
    private var library: Library?

    init(library path: URL, folder: URL) {
        self.path = path
        self.folder = folder
    }

    /// Loads the models ahead of the first sentence.
    func warmUp() {
        queue.async { [self] in
            let started = Date()
            do {
                _ = try load()
                Log.info(String(format: "blue: ready after %.2f s", Date().timeIntervalSince(started)))
            } catch { Log.info("blue: \(error.localizedDescription)") }
        }
    }

    /// Streams `text` as 24 kHz mono samples, a sentence or a clause at a time. `style` is the `.f32` file of a voice.
    func stream(text: String, style: URL) -> AsyncThrowingStream<[Float], Error> {
        AsyncThrowingStream { out in
            let cancelled = Flag()
            out.onTermination = { _ in cancelled.set() }
            queue.async { [self] in
                guard !cancelled.isSet else { return out.finish() }
                do {
                    let library = try load(), style = try Self.style(style)
                    // Short pieces start the sound sooner. Whole sentences where possible, for the melody.
                    let pieces = Sentences.pieces(text, limit: 120)
                    var midSentence = false
                    for (index, piece) in pieces.enumerated() {
                        let startsInside = midSentence
                        midSentence = index < pieces.count - 1 && Sentences.isOpen(piece)
                        // The front end ends a bare piece with a full stop. A comma fits a sentence that goes on.
                        let bare = midSentence && piece.last?.isPunctuation == false
                        try render(bare ? piece + "," : piece, style, library, cancelled) {
                            out.yield(Self.trim($0, start: startsInside, end: midSentence))
                        }
                    }
                    out.finish()
                } catch { out.finish(throwing: error) }
            }
        }
    }

    /// Only on `queue`. After a failure the next call tries again.
    private func load() throws -> Library {
        if library == nil {
            guard let lib = dlopen(path.path, RTLD_NOW) else {
                throw BlueError.library(dlerror().map { String(cString: $0) } ?? "dlopen failed")
            }
            func symbol<T>(_ name: String, _: T.Type = T.self) throws -> T {
                guard let p = dlsym(lib, name) else { throw BlueError.library("no \(name)") }
                return unsafeBitCast(p, to: T.self)
            }
            library = try Library(prepare: symbol("blue_prepare"), tokens: symbol("blue_tokens"), render: symbol("blue_render"))
        }
        var ids = [Int64](repeating: 0, count: 16)
        guard let library, library.prepare(folder.path), library.tokens(folder.path, "a", &ids, ids.count) > 0 else {
            throw BlueError.notLoaded
        }
        return library
    }

    private static func style(_ file: URL) throws -> [Float] {
        let data = try Data(contentsOf: file)
        guard data.count == Blue.styleCount * 4 else { throw BlueError.notLoaded }
        return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }

    /// Each piece starts and ends with silence. Inside a sentence that would sound like a full stop, so little of it stays.
    static func trim(_ samples: [Float], start: Bool, end: Bool) -> [Float] {
        guard let first = samples.firstIndex(where: { abs($0) > 0.005 }),
              let last = samples.lastIndex(where: { abs($0) > 0.005 }) else { return samples }
        return Array(samples[(start ? max(0, first - 1200) : 0)..<(end ? min(samples.count, last + 2400) : samples.count)])
    }

    /// The models take 300 sounds at most, so a longer piece is split at a space near its middle.
    private func render(_ text: String, _ style: [Float], _ library: Library, _ cancelled: Flag, emit: ([Float]) -> Void) throws {
        if cancelled.isSet { return }
        var ids = [Int64](repeating: 0, count: 300)
        let count = library.tokens(folder.path, text, &ids, ids.count)
        if count == 0 { return } // only symbols: nothing to say
        if count > ids.count {
            guard text.count > 1 else { throw BlueError.stopped }
            let middle = text.index(text.startIndex, offsetBy: text.count / 2)
            let cut = text[..<middle].suffix(text.count / 4).lastIndex(where: \.isWhitespace) ?? middle
            try render(String(text[..<cut]), style, library, cancelled, emit: emit)
            try render(String(text[cut...]), style, library, cancelled, emit: emit)
            return
        }
        var audio: UnsafeMutablePointer<Float>?
        let length = library.render(folder.path, ids, count, style, &audio, { pointer in
            Unmanaged<Flag>.fromOpaque(pointer!).takeUnretainedValue().isSet
        }, Unmanaged.passUnretained(cancelled).toOpaque())
        if cancelled.isSet { free(audio); return }
        guard let audio, length > 0 else { throw BlueError.stopped }
        defer { free(audio) }
        emit(try Self.resample(audio, Int(length)))
    }

    /// From the 44.1 kHz of the models to the 24 kHz of the app.
    private static func resample(_ samples: UnsafePointer<Float>, _ count: Int) throws -> [Float] {
        let frames = AVAudioFrameCount(count)
        let source = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let target = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
        guard let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: frames),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: frames),
              let converter = AVAudioConverter(from: source, to: target) else { throw BlueError.stopped }
        input.frameLength = frames
        input.floatChannelData![0].update(from: samples, count: count)
        var sent = false
        let status = converter.convert(to: output, error: nil) { _, state in
            state.pointee = sent ? .endOfStream : .haveData
            defer { sent = true }
            return sent ? nil : input
        }
        guard status != .error, output.frameLength > 0 else { throw BlueError.stopped }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }
}

/// The pack on this Mac: its download, the agreement to its rules, and the engine that uses it.
@MainActor
final class BluePack: ObservableObject {
    enum Status: Equatable {
        case absent
        case downloading(Double)
        case ready
        case failed(String)
    }

    @Published private(set) var status: Status = .absent
    let core: BlueCore
    /// The pack arrived.
    var onReady: () -> Void = {}

    private let folder: URL
    private let source: URL
    private let files: [BlueFile]
    private var task: Task<Void, Never>?

    init(library: URL = EnginePaths.bundled.library.deletingLastPathComponent().appendingPathComponent("libpocket_blue.dylib"),
         folder: URL = Settings.supportDirectory.appendingPathComponent("blue", isDirectory: true),
         source: URL = Blue.release, files: [BlueFile] = Blue.files) {
        core = BlueCore(library: library, folder: folder)
        self.folder = folder
        self.source = source
        self.files = files
        if missing.isEmpty { status = .ready }
    }

    /// The hash was checked before a file got its name, so the size is enough here.
    private var missing: [BlueFile] {
        files.filter { (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent($0.name).path))?[.size] as? Int != $0.bytes }
    }

    /// Over the voices in a menu.
    var menuTitle: String {
        switch status {
        case .absent: "Blue AI Voices · \(Blue.size) download"
        case .downloading(let fraction): "Blue AI Voices · Downloading \(Int(fraction * 100))%"
        case .ready: "Blue AI Voices"
        case .failed: "Blue AI Voices · Download failed"
        }
    }

    /// The style file of a voice, when the pack is here.
    func fileURL(for id: String) -> URL? {
        status == .ready && Blue.isBlue(id) ? folder.appendingPathComponent(id.dropFirst(5) + ".f32") : nil
    }

    /// Fetches what is missing, one file after another. Files that arrived stay after a failure.
    func download() {
        guard task == nil, status != .ready else { return }
        status = .downloading(0)
        Log.info("blue: downloading the voices")
        task = Task {
            do {
                let missing = missing, total = Double(max(files.reduce(0) { $0 + $1.bytes }, 1))
                var done = total - Double(missing.reduce(0) { $0 + $1.bytes })
                for file in missing {
                    let updates = FileDownload.run(from: source.appendingPathComponent(file.name), to: folder.appendingPathComponent(file.name),
                                                   bytes: file.bytes, sha256: file.sha256)
                    for try await fraction in updates { status = .downloading((done + fraction * Double(file.bytes)) / total) }
                    try Task.checkCancellation()
                    done += Double(file.bytes)
                }
                status = .ready
                Log.info("blue: downloaded")
                onReady()
            } catch {
                let cancelled = Task.isCancelled
                status = cancelled ? .absent : .failed(error.localizedDescription)
                if !cancelled { Log.info("blue: download failed: \(error.localizedDescription)") }
            }
            task = nil
        }
    }

    func cancel() { task?.cancel() }

    func delete() {
        cancel()
        try? FileManager.default.removeItem(at: folder)
        status = .absent
        Log.info("blue: deleted the voices")
    }
}
