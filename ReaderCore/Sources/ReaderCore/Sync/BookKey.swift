import Foundation

/// What a book is, the same on every phone: `file:`, `url:` or `text:`. The server knows the book by the hash of this key.
public enum BookKey {
    public static func url(_ url: URL) -> String { "url:" + url.absoluteString }
    public static func text(_ text: String) -> String { "text:" + Checksum.sha256(text) }
    public static func file(_ source: URL) throws -> String { "file:" + (try Checksum.sha256(contentsOf: source)) }

    /// The key of a book on this phone: its article address, else its original file, else its text. Reads whole files,
    /// so call it off the main actor. `urls` are `LibraryItem.articleURLs`; the last one is the address the page gave.
    public static func make(urls: [URL], source: URL?, text: URL) throws -> String {
        if let address = urls.last { return url(address) }
        if let source { return try file(source) }
        return "text:" + (try Checksum.sha256(contentsOf: text))
    }

    /// The book id: hex SHA-256 of the key.
    public static func id(_ key: String) -> String { Checksum.sha256(key) }
}
