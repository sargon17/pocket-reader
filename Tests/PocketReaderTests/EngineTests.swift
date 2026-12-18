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
}
