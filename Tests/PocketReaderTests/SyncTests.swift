import Foundation
import ReaderCore
import XCTest
@testable import PocketReader

/// The Mac side of sync: what it leaves alone when signed out, the hooks in the library and the reader, and, with
/// SYNC_TEST_SERVER (a local server with DEV_LOGIN), two Macs that share a library.
@MainActor
final class SyncTests: XCTestCase {
    private typealias Item = PocketReader.LibraryItem
    private var root: URL!
    private var keychains: [SyncKeychain] = []
    private var defaults: [String: Any?] = [:]
    private let text = "Chapter One\nIt was a fine day. The sun shone on the hills.\nChapter Two\nIt rained all night. Then it stopped."
    /// Never the real server.
    private nonisolated static let nowhere = URL(string: "http://127.0.0.1:9")!

    override func setUp() async throws {
        for key in ["syncedAt", "syncEnded", "syncMobileData"] { defaults[key] = UserDefaults.standard.object(forKey: key) }
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SyncTests-\(UUID())", isDirectory: true)
    }

    override func tearDown() async throws {
        for keychain in keychains { keychain.delete(.token); keychain.delete(.device) }
        for (key, value) in defaults { UserDefaults.standard.set(value, forKey: key) }
        try? FileManager.default.removeItem(at: root)
    }

    private func mac(_ name: String, server: URL = nowhere) throws -> (library: Library, sync: Sync) {
        let library = Library(folder: root.appendingPathComponent(name, isDirectory: true))
        let keychain = SyncKeychain(service: "dev.pocketreader.tests.\(root.lastPathComponent).\(name)")
        keychains.append(keychain)
        return (library, try XCTUnwrap(Sync(library: library, server: server, keychain: keychain)))
    }

    private func files(_ folder: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        for name in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            out[name] = try? Data(contentsOf: folder.appendingPathComponent(name))
        }
        return out
    }

    func testSignedOutChangesNothing() async throws {
        let (library, first) = try mac("a")
        _ = try await library.add(Importer.paste(text))
        XCTAssertFalse(first.signedIn)
        let before = try files(library.folder)
        let (again, sync) = try mac("a")
        sync.foreground()
        sync.changed()
        await sync.refresh()
        await sync.sync().value
        await sync.finish(within: 1)
        XCTAssertEqual(again.items, library.items)
        XCTAssertEqual(try files(library.folder), before)
        XCTAssertNil(before["sync.json"])
    }

    func testNoServerNoSync() { XCTAssertNil(Sync(library: Library(folder: root), server: nil)) }

    func testAnOpenBookFollowsUnlessItPlays() async throws {
        let library = Library(folder: root)
        let item = try await library.add(Importer.paste(text))
        let reader = Reader(item: item, library: library)
        XCTAssertFalse(reader.follow(to: 20)) // still loading
        await reader.open()
        XCTAssertTrue(library.openReader === reader)
        XCTAssertTrue(reader.follow(to: 20))
        XCTAssertEqual(reader.word.offset, 19) // the word that 20 is in
        // It has not moved by itself, so closing it writes no place over one that comes meanwhile.
        library.follow(item.id, to: 40, opened: Date())
        reader.close()
        XCTAssertEqual(library.position(of: item.id), 40)
        XCTAssertNil(library.openReader)

        let settings = ReadingSettings.shared, voiceOn = settings.voiceOn
        settings.voiceOn = false
        defer { settings.voiceOn = voiceOn }
        let playing = Reader(item: item, library: library)
        await playing.open()
        playing.play()
        let word = playing.word
        XCTAssertFalse(playing.follow(to: 0))
        XCTAssertEqual(playing.word, word)
        playing.close()
    }

    func testTheOneTimeCodeOfTheSignIn() throws {
        func code(_ text: String) throws -> String { try SyncSignIn.code(URL(string: text)!) }
        XCTAssertEqual(try code("pocketreader-sync://signed-in?code=abc"), "abc")
        XCTAssertThrowsError(try code("pocketreader-sync://signed-in?error=cancelled")) { XCTAssertEqual($0 as? SyncSignIn.Failure, .cancelled) }
        XCTAssertThrowsError(try code("https://example.com/?code=abc"))
        XCTAssertThrowsError(try code("pocketreader-sync://signed-in"))
    }

    func testTheDeviceIDStaysOnThisMac() throws {
        var keychain = SyncKeychain(service: "dev.pocketreader.tests.\(root.lastPathComponent)", machine: "one")
        keychains.append(keychain)
        let id = try keychain.deviceID()
        XCTAssertEqual(try keychain.deviceID(), id)
        keychain.machine = "two" // the keychain came along to a new Mac
        XCTAssertNotEqual(try keychain.deviceID(), id)
    }

    // MARK: With a server

    private func round(_ macs: Sync...) async throws {
        for sync in macs {
            await sync.sync().value
            XCTAssertNil(sync.failure)
        }
    }

    private func wait(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(done(), what)
    }

    func testTwoMacsShareALibrary() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let server = environment["SYNC_TEST_SERVER"].flatMap(URL.init(string:)) else { throw XCTSkip("no SYNC_TEST_SERVER") }
        let name = UUID().uuidString
        let (a, syncA) = try mac("a", server: server), (b, syncB) = try mac("b", server: server)
        func signIn(_ sync: Sync) async throws { try sync.signedIn(try await sync.client.signIn("auth/dev", ["name": name])) }

        // A book with a cover, a source file and a picture.
        var imported = try Importer.paste(text)
        imported.source = ImportedText.Source(data: Data("# Chapter One".utf8), ext: "md")
        let item = try await a.add(imported)
        try Data([0xFF, 0xD8, 1, 2]).write(to: a.cover(item.id))
        try FileManager.default.createDirectory(at: a.files.assets(item.id), withIntermediateDirectories: true)
        try Data([9, 8, 7]).write(to: a.asset(item.id, "1.png"))
        a.setPosition(20, of: item.id, units: 20, seconds: 60)
        try await signIn(syncA)
        try await signIn(syncB)
        try await round(syncA)
        try await wait("uploaded") { syncA.uploads.isEmpty && !syncA.isSyncing }
        try await round(syncB)
        try await wait("downloaded") { b.items.count == 1 }
        try await round(syncB)
        let copy = try XCTUnwrap(b.items.first)
        XCTAssertNotEqual(copy.id, item.id)
        XCTAssertEqual(copy.title, item.title)
        for (from, to) in [(a.files.file(item.id), b.files.file(copy.id)), (a.files.file(item.id, "json"), b.files.file(copy.id, "json")),
                           (a.cover(item.id), b.cover(copy.id)), (try XCTUnwrap(a.files.source(item.id)), try XCTUnwrap(b.files.source(copy.id))),
                           (a.asset(item.id, "1.png"), b.asset(copy.id, "1.png"))] {
            XCTAssertEqual(try Data(contentsOf: from), try Data(contentsOf: to), to.lastPathComponent)
        }

        // The place, there and back.
        XCTAssertEqual(b.position(of: copy.id), 20)
        b.setPosition(45, of: copy.id, units: 25, seconds: 30)
        try await round(syncB, syncA)
        XCTAssertEqual(a.position(of: item.id), 45)
        a.setPosition(3, of: item.id) // backwards too
        try await round(syncA, syncB)
        XCTAssertEqual(b.position(of: copy.id), 3)

        // The stats add up once, however often they are sent.
        try await round(syncA, syncB, syncA, syncB)
        for library in [a, b] {
            XCTAssertEqual(library.shownLog.allTime.units, 45)
            XCTAssertEqual(library.shownLog.allTime.seconds, 90, accuracy: 0.01)
        }
        XCTAssertEqual(a.readingLog.allTime.units, 20)

        // A new launch goes on from the sidecar.
        let (reopened, syncAgain) = try mac("a", server: server)
        XCTAssertTrue(syncAgain.signedIn)
        XCTAssertEqual(reopened.shownLog.allTime.units, 45)

        // A delete, and nothing left over; the stats stay.
        syncAgain.deleting(try XCTUnwrap(reopened.item(item.id)))
        reopened.delete(item.id)
        try await round(syncAgain, syncB)
        XCTAssertTrue(b.items.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: b.folder.path).sorted(), ["days.json", "library.json", "sync.json"])
        XCTAssertEqual(b.shownLog.allTime.units, 45)

        syncB.signOut()
        let quiet = try files(b.folder)
        await syncB.sync().value
        XCTAssertEqual(try files(b.folder), quiet)
        try await syncAgain.deleteAccount()
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.folder.appendingPathComponent("sync.json").path))
    }
}
