import CryptoKit
import XCTest
@testable import PocketReader

final class VoiceCatalogTests: XCTestCase {
    private let sha = String(repeating: "a", count: 64)

    private func entry(_ id: String, file: String? = nil, sha: String? = nil, bytes: Int = 10, extra: String = "") -> String {
        #"{"id":"\#(id)","name":"\#(id.capitalized)","file":"\#(file ?? id + ".kv")","sha256":"\#(sha ?? self.sha)","bytes":\#(bytes)\#(extra)}"#
    }

    private func decode(_ entries: [String]) throws -> [VoiceInfo] {
        try VoiceCatalog.decode(Data("[\(entries.joined(separator: ","))]".utf8))
    }

    func testDecodesArrayAndAddsMichaelWhenMissing() throws {
        let voices = try decode([entry("alba", extra: #","license":"CC0","source":"x""#)])
        XCTAssertEqual(voices.map(\.id), ["michael", "alba"])
        XCTAssertEqual(voices[1].name, "Alba")
        XCTAssertEqual(voices[1].bytes, 10)
    }

    func testKeepsBundledMichaelFirstAndAllowsItWithoutSize() throws {
        let voices = try decode([entry("michael", sha: "", bytes: 0, extra: #","bundled":true"#), entry("jean")])
        XCTAssertEqual(voices.map(\.id), ["michael", "jean"])
        XCTAssertEqual(voices[0].bundled, true)
    }

    func testRejectsObjectForm() {
        XCTAssertThrowsError(try VoiceCatalog.decode(Data(#"{"voices":[]}"#.utf8)))
    }

    func testRejectsGarbage() {
        XCTAssertThrowsError(try VoiceCatalog.decode(Data("not json".utf8)))
    }

    func testRejectsBadShaAndBytes() throws {
        let voices = try decode([
            entry("short", sha: "ab"),
            entry("nothex", sha: String(repeating: "g", count: 64)),
            entry("long", sha: sha + "0"),
            entry("empty", bytes: 0),
            entry("negative", bytes: -5),
            entry("fine", sha: sha.uppercased()),
        ])
        XCTAssertEqual(voices.map(\.id), ["michael", "fine"])
    }

    func testRejectsFileNamesOutsideThePattern() throws {
        for name in ["../evil.kv", "a/b.kv", ".hidden.kv", "voice.bin", "voice.kv.sh", "spa ce.kv", "", #"back\\slash.kv"#] {
            XCTAssertFalse(VoiceInfo(id: "x", name: "X", file: name, sha256: sha, bytes: 1).hasSafeFileName, name)
        }
        XCTAssertTrue(VoiceInfo(id: "x", name: "X", file: "bill_boerst-2.kv", sha256: sha, bytes: 1).hasSafeFileName)
    }

    func testSkipsUnreadableUnsafeAndDuplicateEntries() throws {
        let voices = try decode([
            entry("ok"),
            #"{"id":"broken","name":"Broken"}"#,
            entry("evil", file: "../evil.kv"),
            entry("ok", file: "dup.kv"),
        ])
        XCTAssertEqual(voices.map(\.id), ["michael", "ok"])
        XCTAssertEqual(voices[1].file, "ok.kv")
    }

    func testShippedCatalogueDecodesWithoutSkippingAnything() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/voices.json")
        let data = try Data(contentsOf: url)
        let listed = try JSONDecoder().decode([VoiceInfo].self, from: data)
        let voices = try VoiceCatalog.decode(data)
        XCTAssertEqual(voices.count, listed.count)
        XCTAssertEqual(voices.first?.id, "michael")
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
        let url = try await VoiceDownloader.download(voice, from: server, to: target)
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
            _ = try await VoiceDownloader.download(voice, from: server, to: target)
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
            _ = try await VoiceDownloader.download(voice, from: server, to: target)
            XCTFail("expected a size error")
        } catch {
            XCTAssertEqual(error as? VoiceError, .sizeMismatch(expected: 200, actual: 100))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), [])
    }

    func testRejectsTraversalAndBadNamesBeforeWritingAnything() async throws {
        let data = Data(repeating: 5, count: 64)
        try publish(data, as: "evil.kv")
        for name in ["../evil.kv", "sub/evil.kv", ".evil.kv", "evil.bin", "/etc/evil.kv", ""] {
            let voice = VoiceInfo(id: "evil", name: "Evil", file: name, sha256: sha(data), bytes: data.count)
            do {
                _ = try await VoiceDownloader.download(voice, from: server, to: target)
                XCTFail("expected a rejection for \(name)")
            } catch {
                XCTAssertEqual(error as? VoiceError, .invalidFileName(name), name)
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path), "the voices folder must not even be created")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("evil.kv").path))
    }

    func testRejectsPlainHTTPBaseURL() async throws {
        let voice = VoiceInfo(id: "a", name: "A", file: "a.kv", sha256: String(repeating: "0", count: 64), bytes: 1)
        do {
            _ = try await VoiceDownloader.download(voice, from: URL(string: "http://example.com/")!, to: target)
            XCTFail("expected a rejection")
        } catch {
            XCTAssertEqual(error as? VoiceError, .unsupportedURL("http"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    func testMissingFileFails() async {
        let voice = VoiceInfo(id: "gone", name: "Gone", file: "gone.kv", sha256: String(repeating: "0", count: 64), bytes: 1)
        do {
            _ = try await VoiceDownloader.download(voice, from: server, to: target)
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

    @MainActor func testStoreIgnoresDownloadedFileWithWrongSize() throws {
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 10).write(to: target.appendingPathComponent("half.kv"))
        let sha = String(repeating: "a", count: 64)
        let half = VoiceInfo(id: "half", name: "Half", file: "half.kv", sha256: sha, bytes: 20)
        let whole = VoiceInfo(id: "whole", name: "Whole", file: "half.kv", sha256: sha, bytes: 10)
        let store = VoiceStore(voices: [VoiceCatalog.fallback, half, whole], bundledDirectory: nil,
                               downloadDirectory: target, baseURL: { self.server })
        XCTAssertNil(store.fileURL(for: "half"))
        XCTAssertNotNil(store.fileURL(for: "whole"))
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
