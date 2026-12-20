import AppKit
import Foundation
import PDFKit
import ReaderCore
import UniformTypeIdentifiers

struct ImportedText: Sendable {
    var title: String
    var author: String?
    var body: String
    var details = Details()
    /// The image of the cover, as it was in the file.
    var cover: Data?
}

/// What belongs to a text and does not change while reading. Kept apart from the list, which is saved often.
struct Details: Codable, Sendable {
    var chapters: [Chapter] = []
    /// Where the pages of a PDF start.
    var pages: [Int] = []
}

enum Importer {
    static let types: [UTType] = [.pdf, .epub, .plainText, UTType("net.daringfireball.markdown"), UTType(filenameExtension: "md")].compactMap { $0 }
    static let extensions: Set<String> = ["pdf", "epub", "txt", "text", "md", "markdown"]

    /// Reads a file. Not on the main actor: a long PDF takes seconds.
    static func read(_ url: URL) async throws -> ImportedText {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let name = url.deletingPathExtension().lastPathComponent
        switch url.pathExtension.lowercased() {
        case "epub":
            let book = try EPUB.read(url)
            return try make(title: book.title ?? name, author: book.author, text: book.text, details: Details(chapters: book.chapters), cover: book.cover)
        case "pdf":
            guard let document = PDFDocument(url: url) else { throw ImportError.damaged }
            guard !document.isLocked else { throw ImportError.protected }
            let pages = (0..<document.pageCount).map { i in autoreleasepool { document.page(at: i)?.string ?? "" } }
            let (text, starts) = PDFText.read(pages: pages)
            // Scans have no text, or a few stray marks.
            guard text.count >= 20 * max(pages.count / 10, 1) else { throw ImportError.scanned }
            let title = (document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)?.trimmingCharacters(in: .whitespaces)
            let author = document.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String
            var imported = try make(title: title.flatMap { $0.isEmpty ? nil : $0 } ?? name, author: author, text: text)
            imported.details = Details(chapters: PDFText.chapters(outline(of: document), starts: starts, in: Book(imported.body)), pages: starts)
            imported.cover = document.page(at: 0).map { $0.thumbnail(of: CGSize(width: 900, height: 900), for: .cropBox) }.flatMap(Cover.png)
            return imported
        case "md", "markdown":
            let (text, chapters) = Markdown.read(try plain(url))
            return try make(title: name, text: text, details: Details(chapters: chapters))
        case "txt", "text", "":
            return try make(title: name, text: try plain(url))
        default:
            throw ImportError.unsupported
        }
    }

    /// The title of pasted text is its first words.
    static func paste(_ text: String) throws -> ImportedText {
        var imported = try make(title: "", text: text)
        let first = imported.body.prefix { $0 != "\n" }
        imported.title = first.count <= 60 ? String(first) : first.prefix(60).split(separator: " ").dropLast().joined(separator: " ") + "…"
        return imported
    }

    private static func outline(of document: PDFDocument) -> [(title: String, page: Int, level: Int)] {
        var out: [(String, Int, Int)] = []
        func walk(_ node: PDFOutline, _ level: Int) {
            for child in (0..<node.numberOfChildren).compactMap(node.child(at:)) {
                if let title = child.label.map(Book.clean), !title.isEmpty, let page = (child.destination ?? (child.action as? PDFActionGoTo)?.destination)?.page {
                    out.append((title, document.index(for: page), level))
                }
                if level < 1 { walk(child, level + 1) }
            }
        }
        if let root = document.outlineRoot { walk(root, 0) }
        return out
    }

    private static func make(title: String, author: String? = nil, text: String, details: Details = Details(), cover: Data? = nil) throws -> ImportedText {
        let body = Book.clean(text)
        guard body.contains(where: { $0.isLetter || $0.isNumber }) else { throw ImportError.empty }
        return ImportedText(title: title, author: author.flatMap { $0.isEmpty ? nil : $0 }, body: body, details: details, cover: cover)
    }

    private static func plain(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        if let text = String(data: data, encoding: .utf8) { return text }
        var text: NSString?
        let found = NSString.stringEncoding(for: data, encodingOptions: nil, convertedString: &text, usedLossyConversion: nil)
        guard found != 0, let text else { throw ImportError.damaged }
        return text as String
    }
}
