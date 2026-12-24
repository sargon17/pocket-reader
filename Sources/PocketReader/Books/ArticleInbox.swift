import Foundation

/// Links to web articles that wait to be imported, one small file each, so a link outlives a quit or a failure.
struct ArticleInbox {
    struct Entry: Codable, Identifiable {
        let id: UUID
        let url: URL
        let created: Date
    }

    private let folder: URL

    init(folder: URL? = nil) throws {
        if let folder {
            self.folder = folder
        } else {
            self.folder = Settings.supportDirectory.appendingPathComponent("ArticleInbox", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
    }

    /// The entire input must be one HTTPS URL. Pasted prose stays on the text import path.
    static func articleURL(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              var components = URLComponents(string: text),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else { return nil }
        components.scheme = "https"
        components.host = host.lowercased()
        components.fragment = nil
        if components.port == 443 { components.port = nil }
        if components.path.isEmpty { components.path = "/" }
        return components.url
    }

    static func xStatusID(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              (url.port ?? 443) == 443, let host = url.host?.lowercased(),
              ["x.com", "www.x.com", "mobile.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com"].contains(host)
        else { return nil }
        let path = url.pathComponents
        guard (path.count == 4 && path[2] == "status") ||
              (path.count == 5 && path[1...3] == ["i", "web", "status"]),
              let id = path.last, UInt64(id) != nil,
              id.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return id
    }

    @discardableResult
    func enqueue(_ url: URL) throws -> Entry {
        guard let url = Self.articleURL(url.absoluteString) else { throw InboxError.invalidURL }
        let entry = Entry(id: UUID(), url: url, created: Date())
        try JSONEncoder().encode(entry).write(to: file(entry.id), options: .atomic)
        return entry
    }

    func entries() throws -> [Entry] {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        return files.filter { $0.pathExtension == "json" }.compactMap { url -> Entry? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            guard let entry = try? JSONDecoder().decode(Entry.self, from: data),
                  file(entry.id).lastPathComponent == url.lastPathComponent,
                  Self.articleURL(entry.url.absoluteString) == entry.url else {
                try? FileManager.default.moveItem(at: url, to: url.appendingPathExtension("invalid"))
                return nil
            }
            return entry
        }.sorted { $0.created < $1.created }
    }

    func remove(_ entry: Entry) throws {
        try FileManager.default.removeItem(at: file(entry.id))
    }

    private func file(_ id: UUID) -> URL { folder.appendingPathComponent("\(id).json") }
}

enum InboxError: LocalizedError {
    case unavailable, invalidURL

    var errorDescription: String? {
        switch self {
        case .unavailable: "The article queue is unavailable."
        case .invalidURL: "Use a single HTTPS article link."
        }
    }
}
