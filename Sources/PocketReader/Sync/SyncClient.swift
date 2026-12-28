import Foundation
import ReaderCore

/// Why a call to the sync server did not work.
enum SyncFailure: Error, Equatable {
    case unauthorized, full, tooLarge, noBook, notFound, busy, refused, server, offline, waitingForWiFi

    var message: String {
        switch self {
        case .offline: "Can’t reach the sync server. It will try again."
        case .busy, .server: "The sync server has a problem. It will try again."
        case .full: "Your space on the server is full, so new books stay on this Mac."
        case .tooLarge: "A book is too large to sync."
        case .waitingForWiFi: "Books wait for Wi‑Fi."
        case .unauthorized: "You’re signed out."
        case .noBook, .notFound, .refused: "The sync server didn’t accept this."
        }
    }
}

struct SyncSession: Decodable, Sendable {
    var token: String
    var user: String
}

/// The calls of docs/Sync.md. Book files go from and to disk, never whole through memory.
struct SyncClient: Sendable {
    let base: URL
    /// Nothing of it is kept on disk: no cache, no cookies.
    private let session = URLSession(configuration: .ephemeral)

    init(base: URL) { self.base = base }

    func signIn(_ path: String, _ body: [String: String]) async throws -> SyncSession {
        var request = request("POST", path)
        request.httpBody = try JSONEncoder().encode(body)
        return try JSONDecoder().decode(SyncSession.self, from: try await send(request))
    }

    func signOut(token: String) async throws { _ = try await send(request("POST", "auth/signout", token: token)) }

    func deleteAccount(token: String) async throws { _ = try await send(request("DELETE", "account", token: token)) }

    /// Places and stats: on any connection.
    func sync(_ body: SyncRequest, token: String) async throws -> SyncResponse {
        var request = request("POST", "sync", token: token)
        request.httpBody = try JSONEncoder().encode(body)
        return try JSONDecoder().decode(SyncResponse.self, from: try await send(request))
    }

    func upload(_ file: URL, sha256: String, book: String, token: String, anyNetwork: Bool) async throws {
        var request = request("PUT", "books/\(book)/content", token: token, anyNetwork: anyNetwork)
        request.setValue(sha256, forHTTPHeaderField: "X-Content-SHA256")
        request.setValue("application/zip", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await transfer { try await session.upload(for: request, fromFile: file) }
        try check(response, data)
    }

    /// The zip of a book, written to `file`.
    func download(book: String, to file: URL, token: String, anyNetwork: Bool) async throws {
        let request = request("GET", "books/\(book)/content", token: token, anyNetwork: anyNetwork)
        let (temporary, response) = try await transfer { try await session.download(for: request) }
        defer { try? FileManager.default.removeItem(at: temporary) }
        try check(response, Data())
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: temporary, to: file)
    }

    private func request(_ method: String, _ path: String, token: String? = nil, anyNetwork: Bool = true) -> URLRequest {
        var request = URLRequest(url: base.appending(path: path))
        request.httpMethod = method
        request.timeoutInterval = 30
        request.allowsExpensiveNetworkAccess = anyNetwork
        request.allowsConstrainedNetworkAccess = anyNetwork
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if method == "POST" { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return request
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await transfer { try await session.data(for: request) }
        try check(response, data)
        return data
    }

    private func transfer<T>(_ call: () async throws -> T) async throws -> T {
        do { return try await call() } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw error.networkUnavailableReason == nil ? SyncFailure.offline : SyncFailure.waitingForWiFi
        }
    }

    private func check(_ response: URLResponse, _ data: Data) throws {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard !(200..<300).contains(status) else { return }
        Log.info("sync server answered \(status): \(String(decoding: data.prefix(200), as: UTF8.self))")
        throw switch status {
        case 401: SyncFailure.unauthorized
        case 404: SyncFailure.notFound
        case 409: SyncFailure.noBook
        case 413: SyncFailure.tooLarge
        case 429, 503: SyncFailure.busy
        case 507: SyncFailure.full
        case 400..<500: SyncFailure.refused
        default: SyncFailure.server
        }
    }
}
