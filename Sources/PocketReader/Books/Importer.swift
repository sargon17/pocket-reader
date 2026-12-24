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
    /// The pictures of the text, as stored: the names the figures in `details.structure` carry.
    var assets: [String: Data] = [:]
    /// The file as it was picked, kept so a later parser can read it again.
    var source: Source?

    struct Source: Sendable {
        var data: Data
        var ext: String
    }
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
            var structure = book.structure
            let assets = Assets.prepare(&structure, files: book.assets)
            return try make(title: book.title ?? name, author: book.author, text: book.text,
                            details: Details(chapters: book.chapters, version: ParserVersion.epub, structure: structure), cover: book.cover,
                            assets: assets, source: try source(url, "epub"))
        case "pdf":
            guard let document = PDFDocument(url: url) else { throw ImportError.damaged }
            guard !document.isLocked else { throw ImportError.protected }
            let layouts = PDFReader.layouts(of: document)
            var (text, structure, starts) = PDFText.build(layouts)
            var pageCount = document.pageCount
            if text.isEmpty {
                // No fonts or places from PDFKit: the plain text of each page, as before.
                let pages = (0..<document.pageCount).map { i in autoreleasepool { document.page(at: i)?.string ?? "" } }
                (text, starts) = PDFText.read(pages: pages)
                structure = Structure()
                pageCount = pages.count
            } else {
                // The pictures are cut out when they are first shown (`PictureCutter`).
                structure.placeFigures(in: layouts, longEdge: Assets.longEdge)
            }
            // Scans have no text, or a few stray marks.
            guard text.count >= 20 * max(pageCount / 10, 1) else { throw ImportError.scanned }
            let title = (document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)?.trimmingCharacters(in: .whitespaces)
            let author = document.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String
            let chapters = PDFText.chapters(outline(of: document), starts: starts, in: Book(Book.clean(text)))
            return try make(title: PDFText.title(metadata: title, layouts: layouts, fallback: name), author: author, text: text,
                            details: Details(chapters: chapters, pages: starts, version: ParserVersion.pdf, structure: structure),
                            cover: document.page(at: 0).map { $0.thumbnail(of: CGSize(width: 900, height: 900), for: .cropBox) }.flatMap(Cover.png),
                            source: try source(url, "pdf"))
        case "md", "markdown":
            // Pictures beside the file: those that cannot be read are left out.
            let folder = url.deletingLastPathComponent()
            let document = Markdown.parse(try plain(url)) { path in
                path.hasPrefix("/") ? nil : try? Data(contentsOf: folder.appendingPathComponent(path))
            }
            var structure = document.structure
            let assets = Assets.prepare(&structure, files: document.assets)
            return try make(title: name, text: document.text, details: Details(chapters: document.chapters, version: ParserVersion.markdown, structure: structure),
                            assets: assets, source: try source(url, "md"))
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

    /// The parser version that made a book of this file type, or nil when nothing in it depends on a parser.
    static func version(forExtension ext: String) -> Int? {
        switch ext.lowercased() {
        case "epub": ParserVersion.epub
        case "md", "markdown": ParserVersion.markdown
        case "pdf": ParserVersion.pdf
        default: nil
        }
    }

    private static func source(_ url: URL, _ ext: String) throws -> ImportedText.Source {
        ImportedText.Source(data: try Data(contentsOf: url, options: .mappedIfSafe), ext: ext)
    }

    private static func make(title: String, author: String? = nil, text: String, details: Details = Details(), cover: Data? = nil,
                                         assets: [String: Data] = [:], source: ImportedText.Source? = nil) throws -> ImportedText {
        let body = Book.clean(text)
        guard body.contains(where: { $0.isLetter || $0.isNumber }) else { throw ImportError.empty }
        var details = details
        // Structure, chapters and pages point into the text as the parser made it; if cleaning changed it, none of them lines up.
        if body != text, details.structure != nil || !details.chapters.isEmpty || !details.pages.isEmpty {
            Log.info("text of \"\(title)\" changed in cleaning: structure, chapters and pages dropped")
            details.structure = nil
            details.chapters = []
            details.pages = []
        }
        details.structure = details.structure?.validated(for: Book(body))
        return ImportedText(title: title, author: author.flatMap { $0.isEmpty ? nil : $0 }, body: body, details: details, cover: cover,
                            assets: details.structure == nil ? [:] : assets, source: source)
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
