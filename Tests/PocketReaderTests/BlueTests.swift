import CryptoKit
import XCTest
@testable import PocketReader

@MainActor
final class BlueTests: XCTestCase {
    private var root: URL!
    private var server: URL { root.appendingPathComponent("server", isDirectory: true) }
    private var target: URL { root.appendingPathComponent("blue", isDirectory: true) }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("pr-blue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func publish(_ name: String, _ text: String, sha256: String? = nil) throws -> BlueFile {
        let data = Data(text.utf8)
        try data.write(to: server.appendingPathComponent(name))
        return BlueFile(name: name, bytes: data.count, sha256: sha256 ?? SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }

    private func pack(_ files: [BlueFile]) -> BluePack {
        BluePack(library: root.appendingPathComponent("none.dylib"), folder: target, source: server, files: files)
    }

    /// Waits for the end of the download.
    private func settle(_ pack: BluePack) async throws {
        for _ in 0..<200 {
            if case .downloading = pack.status { try await Task.sleep(for: .milliseconds(20)) } else { return }
        }
        XCTFail("the download did not end")
    }

    func testTheListOfFiles() {
        XCTAssertEqual(Blue.files.count, 22)
        XCTAssertEqual(Set(Blue.files.map(\.name)).count, 22)
        XCTAssertTrue(Blue.files.allSatisfy { $0.sha256.count == 64 && $0.bytes > 0 })
        XCTAssertEqual(Blue.voices.count, 15)
        XCTAssertEqual(Blue.voices.first, "blue.michael")
        XCTAssertEqual(Blue.name("blue.emma"), "Blue Emma")
        XCTAssertFalse(Blue.isBlue("michael"), "the plain id is the Pocket TTS voice")
    }

    func testDownloadsThenDeletes() async throws {
        let pack = pack([try publish("vocab.json", "{}"), try publish("emma.f32", "style")])
        var arrived = 0
        pack.onReady = { arrived += 1 }
        XCTAssertEqual(pack.status, .absent)
        XCTAssertNil(pack.fileURL(for: "blue.emma"))
        pack.download()
        try await settle(pack)
        XCTAssertEqual(pack.status, .ready)
        XCTAssertEqual(arrived, 1)
        XCTAssertEqual(pack.fileURL(for: "blue.emma"), target.appendingPathComponent("emma.f32"))
        XCTAssertNil(pack.fileURL(for: "michael"))
        pack.delete()
        XCTAssertEqual(pack.status, .absent)
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    func testAWrongFileFailsAndTheNextTryGoesOn() async throws {
        let good = try publish("vocab.json", "{}"), bad = try publish("emma.f32", "style", sha256: String(repeating: "0", count: 64))
        let first = pack([good, bad])
        first.download()
        try await settle(first)
        XCTAssertEqual(first.status, .failed(VoiceError.checksumMismatch.localizedDescription))
        XCTAssertNil(first.fileURL(for: "blue.emma"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), ["vocab.json"])

        try FileManager.default.removeItem(at: server.appendingPathComponent("vocab.json")) // here already: not asked for again
        let second = pack([good, try publish("emma.f32", "style")])
        XCTAssertEqual(second.status, .absent)
        second.download()
        try await settle(second)
        XCTAssertEqual(second.status, .ready)
    }

    func testWithoutTheLibraryTheVoiceFails() async {
        do {
            for try await _ in pack([]).core.stream(text: "Hello.", style: target.appendingPathComponent("emma.f32")) {}
            XCTFail("expected an error")
        } catch {
            guard case .library = error as? BlueError else { return XCTFail("\(error)") }
        }
    }

    func testTrimKeepsALittleSilenceInsideASentence() {
        let samples = [Float](repeating: 0, count: 5000) + [0.5, 0.5] + [Float](repeating: 0, count: 5000)
        XCTAssertEqual(BlueCore.trim(samples, start: false, end: false).count, samples.count)
        XCTAssertEqual(BlueCore.trim(samples, start: true, end: true).count, 1200 + 2 + 2399)
        XCTAssertEqual(BlueCore.trim([0, 0, 0], start: true, end: true), [0, 0, 0])
    }

    /// A no to the rules changes nothing and downloads nothing.
    func testNoToTheRules() async throws {
        let app = AppState.shared, saved = (app.voice, Settings.blueAgreed, app.agreeToBlue)
        defer { (app.voice, Settings.blueAgreed, app.agreeToBlue) = saved }
        try XCTSkipIf(app.blue.status == .ready)
        app.voice = Settings.defaultVoice
        Settings.blueAgreed = false
        var asked: [String] = [], selected = false
        let answered = expectation(description: "asked")
        app.agreeToBlue = { asked.append($0); answered.fulfill(); return false }
        app.selectVoice("blue.emma") { selected = true }
        await fulfillment(of: [answered], timeout: 2)
        XCTAssertEqual(asked, ["blue.emma"])
        XCTAssertFalse(selected)
        XCTAssertEqual(app.voice, Settings.defaultVoice)
        XCTAssertFalse(Settings.blueAgreed)
        XCTAssertEqual(app.blue.status, .absent)
    }

    /// The real voice. Skipped unless build/blue-test has the two dylibs (build/blue, and the ONNX Runtime of build/engine)
    /// and build/bluepack the files of the release `voice-blue-v3-en_2026-12`.
    func testTheRealVoiceSpeaks() async throws {
        let build = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("build")
        let library = build.appendingPathComponent("blue-test/libpocket_blue.dylib"), folder = build.appendingPathComponent("bluepack")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: library.path) && FileManager.default.fileExists(atPath: folder.appendingPathComponent("emma.f32").path))
        let core = BlueCore(library: library, folder: folder)
        func speak(_ text: String) async throws -> [Float] {
            var all: [Float] = []
            for try await block in core.stream(text: text, style: folder.appendingPathComponent("emma.f32")) { all += block }
            return all
        }
        let speech = try await speak("The sun shone on the hills. It rained all night, and then, at last, it stopped.")
        XCTAssertGreaterThan(speech.count, 3 * 24_000)
        XCTAssertLessThan(speech.count, 9 * 24_000)
        XCTAssertGreaterThan(speech.map(abs).max() ?? 0, 0.1)
        XCTAssertFalse(Silences.find(speech).isEmpty)
        let symbols = try await speak("* * *")
        XCTAssertTrue(symbols.isEmpty)
        // Far over the 300 sounds that the models take at once, without a place to stop.
        let long = try await speak(Array(repeating: "wonderful", count: 60).joined(separator: " "))
        XCTAssertGreaterThan(long.count, 15 * 24_000)
    }
}
