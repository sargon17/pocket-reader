import XCTest
@testable import PocketReader

final class EngineTests: XCTestCase {
    private let missing = EnginePaths(library: URL(fileURLWithPath: "/nonexistent/libpocket_tts.dylib"),
                                      modelsDirectory: URL(fileURLWithPath: "/nonexistent/models"),
                                      voicesDirectory: URL(fileURLWithPath: "/nonexistent/voices"))

    func testMissingLibraryThrowsInsteadOfCrashing() {
        XCTAssertThrowsError(try EngineCore(paths: missing)) { error in
            guard case EngineError.libraryMissing = error else { return XCTFail("got \(error)") }
        }
    }

    @MainActor func testEngineReportsFailureAndRefusesToStream() async throws {
        let engine = SpeechEngine(paths: missing)
        XCTAssertEqual(engine.status, .loading)
        engine.start()
        for _ in 0..<100 where engine.status == .loading { try await Task.sleep(nanoseconds: 20_000_000) }
        guard case .failed(let message) = engine.status else { return XCTFail("status \(engine.status)") }
        XCTAssertTrue(message.contains("Engine library not found"))

        do {
            for try await _ in engine.stream(text: "Hello", voiceFile: URL(fileURLWithPath: "/x.kv")) {}
            XCTFail("expected notReady")
        } catch {
            guard case EngineError.notReady = error else { return XCTFail("got \(error)") }
        }
    }

    @MainActor func testStreamFailureMarksEngineFailed() async {
        let engine = SpeechEngine(paths: missing)
        engine.noteStreamFailure(URLError(.cancelled)) // not an engine failure
        XCTAssertEqual(engine.status, .loading)
        engine.noteStreamFailure(EngineError.generationFailed)
        XCTAssertEqual(engine.status, .failed(EngineError.generationFailed.localizedDescription))
    }

    func testDrainFreesEveryChunkEvenWhenEmpty() throws {
        // Fake engine: an empty chunk, a 3-sample chunk, an empty chunk, then the end.
        var script: [(Int32, Int32)] = [(1, 0), (1, 3), (1, 0), (0, 0)]
        var allocated = 0, freed = 0
        var yielded = [[Float]]()
        try EngineCore.drain(read: { samples, count in
            let (rc, n) = script.removeFirst()
            if rc == 1 {
                samples = .allocate(capacity: max(Int(n), 1)); samples!.initialize(repeating: 0.5, count: max(Int(n), 1))
                allocated += 1
            }
            count = n
            return rc
        }, free: { $0?.deallocate(); freed += 1 }, cancelled: { false }, yield: { yielded.append($0) })
        XCTAssertEqual(allocated, 3)
        XCTAssertEqual(freed, 3)
        XCTAssertEqual(yielded, [[0.5, 0.5, 0.5]])
    }

    func testDrainThrowsOnFailureAndStopsWhenCancelled() {
        XCTAssertThrowsError(try EngineCore.drain(read: { _, _ in -1 }, free: { _ in }, cancelled: { false }, yield: { _ in })) {
            XCTAssertEqual($0 as? EngineError, .generationFailed)
        }
        var reads = 0
        XCTAssertNoThrow(try EngineCore.drain(read: { _, _ in reads += 1; return 0 }, free: { _ in }, cancelled: { true }, yield: { _ in }))
        XCTAssertEqual(reads, 0)
    }
}
