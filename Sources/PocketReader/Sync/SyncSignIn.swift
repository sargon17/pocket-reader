import AppKit
import AuthenticationServices
import ReaderCore
import os

/// Sign in with Apple on Apple's web page: its native button works only in apps from the App Store. The page answers
/// the server, and the server gives this app a one-time code that works only with the secret made here (docs/Sync.md in
/// the iPhone app's repository).
@MainActor
final class SyncSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    enum Failure: Error { case cancelled, unavailable, busy, failed }

    nonisolated static let scheme = "pocketreader-sync"
    private let window: NSWindow
    private var session: ASWebAuthenticationSession?

    init(window: NSWindow) { self.window = window }

    func run(_ client: SyncClient) async throws -> SyncSession {
        let verifier = Self.secret()
        let page = client.base.appending(path: "auth/apple/web")
            .appending(queryItems: [URLQueryItem(name: "challenge", value: Checksum.sha256(verifier))])
        let answer = try await open(page)
        return try await client.signIn("auth/apple/web", ["code": try Self.code(answer), "verifier": verifier])
    }

    private func open(_ page: URL) async throws -> URL {
        defer { session = nil }
        return try await withCheckedThrowingContinuation { done in
            let waiting = OSAllocatedUnfairLock<CheckedContinuation<URL, any Error>?>(initialState: done)
            // The system calls this on a thread of its own.
            let finish: @Sendable (URL?, (any Error)?) -> Void = { url, error in
                guard let done = waiting.withLock({ done in defer { done = nil }; return done }) else { return }
                if let url { return done.resume(returning: url) }
                let closed = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                if !closed { Log.info("sync: sign-in page: \(String(describing: error))") }
                done.resume(throwing: closed ? Failure.cancelled : Failure.failed)
            }
            let session = ASWebAuthenticationSession(url: page, callback: .customScheme(Self.scheme), completionHandler: finish)
            session.presentationContextProvider = self
            self.session = session
            // When it cannot start, the system may not call back.
            if !session.start() { finish(nil, nil) }
        }
    }

    /// The one-time code in the address the server ended with.
    nonisolated static func code(_ answer: URL) throws -> String {
        let items = URLComponents(url: answer, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if answer.scheme == scheme, let code = value("code"), !code.isEmpty { return code }
        throw switch value("error") {
        case "cancelled": Failure.cancelled
        case "unavailable": Failure.unavailable
        case "busy": Failure.busy
        default: Failure.failed
        }
    }

    private static func secret() -> String {
        var random = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &random)) }.joined()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window }
}
