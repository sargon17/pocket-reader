import CryptoKit
import XCTest
@testable import PocketReader

final class VoiceCatalogTests: XCTestCase {
    private func json(_ s: String) -> Data { Data(s.utf8) }

    func testDecodesArrayAndAddsMichaelWhenMissing() throws {
        let voices = try VoiceCatalog.decode(json("""
        [{"id":"alba","name":"Alba","file":"alba.kv","sha256":"ab","bytes":10,"license":"CC0","source":"x"}]
        """))
        XCTAssertEqual(voices.map(\.id), ["michael", "alba"])
        XCTAssertEqual(voices[1].name, "Alba")
        XCTAssertEqual(voices[1].bytes, 10)
    }

    func testDecodesWrappedObjectAndKeepsBundledMichaelFirst() throws {
        let voices = try VoiceCatalog.decode(json("""
        {"voices":[{"id":"michael","name":"Michael","file":"michael.kv","sha256":"cd","bytes":5,"bundled":true},
                   {"id":"jean","name":"Jean","file":"jean.kv","sha256":"ef","bytes":7}]}
        """))
        XCTAssertEqual(voices.map(\.id), ["michael", "jean"])
        XCTAssertEqual(voices[0].bundled, true)
    }

    func testSkipsBadEntriesAndUnsafeFileNames() throws {
        let voices = try VoiceCatalog.decode(json("""
        [{"id":"ok","name":"Ok","file":"ok.kv","sha256":"aa","bytes":1},
         {"id":"broken","name":"Broken"},
         {"id":"evil","name":"Evil","file":"../evil.kv","sha256":"aa","bytes":1},
         {"id":"ok","name":"Duplicate","file":"dup.kv","sha256":"aa","bytes":1}]
        """))
        XCTAssertEqual(voices.map(\.id), ["michael", "ok"])
        XCTAssertEqual(voices[1].name, "Ok")
    }

    func testShippedCatalogueDecodes() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/voices.json")
        let voices = try VoiceCatalog.decode(Data(contentsOf: url))
        XCTAssertEqual(voices.first?.id, "michael")
        XCTAssertTrue(voices.allSatisfy { $0.bytes > 0 && $0.sha256.count == 64 })
    }

    func testRejectsGarbage() {
        XCTAssertThrowsError(try VoiceCatalog.decode(json("not json")))
    }
}

final class VoiceDownloadTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("pr-voices-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("server"), withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private var server: URL { root.appendingPathComponent("server", isDirectory: true) }
    private var target: URL { root.appendingPathComponent("voices", isDirectory: true) }

    private func sha(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    private func publish(_ data: Data, as file: String) throws {
        try data.write(to: server.appendingPathComponent(file))
    }

    func testDownloadsVerifiesAndInstalls() async throws {
        let data = Data((0..<4096).map { UInt8($0 % 251) })
        try publish(data, as: "alba.kv")
        let voice = VoiceInfo(id: "alba", name: "Alba", file: "alba.kv", sha256: sha(data).uppercased(), bytes: data.count)
        let url = try await VoiceDownloader.download(voice, from: server, to: target) { _ in }
        XCTAssertEqual(url, target.appendingPathComponent("alba.kv"))
        XCTAssertEqual(try Data(contentsOf: url), data)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: target.path)
        XCTAssertEqual(leftovers, ["alba.kv"])
    }

    func testChecksumMismatchIsRejectedAndNothingInstalled() async throws {
        let data = Data(repeating: 7, count: 1024)
        try publish(data, as: "bad.kv")
        let voice = VoiceInfo(id: "bad", name: "Bad", file: "bad.kv", sha256: sha(Data("other".utf8)), bytes: data.count)
        do {
            _ = try await VoiceDownloader.download(voice, from: server, to: target) { _ in }
            XCTFail("expected a checksum error")
        } catch {
            XCTAssertEqual(error as? VoiceError, .checksumMismatch)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), [])
    }

    func testSizeMismatchIsRejected() async throws {
        let data = Data(repeating: 1, count: 100)
        try publish(data, as: "short.kv")
        let voice = VoiceInfo(id: "short", name: "Short", file: "short.kv", sha256: sha(data), bytes: 200)
        do {
            _ = try await VoiceDownloader.download(voice, from: server, to: target) { _ in }
            XCTFail("expected a size error")
        } catch {
            XCTAssertEqual(error as? VoiceError, .sizeMismatch(expected: 200, actual: 100))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), [])
    }

    func testMissingFileFails() async {
        let voice = VoiceInfo(id: "gone", name: "Gone", file: "gone.kv", sha256: "00", bytes: 1)
        do {
            _ = try await VoiceDownloader.download(voice, from: server, to: target) { _ in }
            XCTFail("expected an error")
        } catch {}
    }

    @MainActor func testStoreDownloadsThenDeletes() async throws {
        let data = Data(repeating: 9, count: 2048)
        try publish(data, as: "eve.kv")
        let bundled = root.appendingPathComponent("bundled", isDirectory: true)
        try FileManager.default.createDirectory(at: bundled, withIntermediateDirectories: true)
        try Data([1]).write(to: bundled.appendingPathComponent("michael.kv"))
        let eve = VoiceInfo(id: "eve", name: "Eve", file: "eve.kv", sha256: sha(data), bytes: data.count)
        let store = VoiceStore(voices: [VoiceCatalog.fallback, eve], bundledDirectory: bundled,
                               downloadDirectory: target, baseURL: { self.server })

        XCTAssertEqual(store.availability(of: VoiceCatalog.fallback), .bundled)
        XCTAssertEqual(store.availability(of: eve), .remote(bytes: data.count))
        XCTAssertNil(store.fileURL(for: "eve"))

        store.download("eve")
        for _ in 0..<100 where store.fileURL(for: "eve") == nil { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(store.availability(of: eve), .downloaded)
        XCTAssertNotNil(store.fileURL(for: "eve"))

        store.delete("michael") // the bundled voice cannot be deleted
        XCTAssertNotNil(store.fileURL(for: "michael"))
        store.delete("eve")
        XCTAssertNil(store.fileURL(for: "eve"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent("eve.kv").path))
    }

    @MainActor func testStoreReportsFailureForBadChecksum() async throws {
        let data = Data(repeating: 3, count: 512)
        try publish(data, as: "mary.kv")
        let mary = VoiceInfo(id: "mary", name: "Mary", file: "mary.kv", sha256: String(repeating: "0", count: 64), bytes: data.count)
        let store = VoiceStore(voices: [VoiceCatalog.fallback, mary], bundledDirectory: nil,
                               downloadDirectory: target, baseURL: { self.server })
        var message: String?
        store.onError = { message = $0 }
        store.download("mary")
        for _ in 0..<100 where message == nil { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertNotNil(message)
        XCTAssertNil(store.fileURL(for: "mary"))
        guard case .failed = store.availability(of: mary) else { return XCTFail("expected .failed") }
    }
}
