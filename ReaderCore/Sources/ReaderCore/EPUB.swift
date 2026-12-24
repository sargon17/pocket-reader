import Foundation
import ZIPFoundation

public enum ImportError: LocalizedError, Equatable {
    case damaged, protected, scanned, empty, unsupported

    public var errorDescription: String? {
        switch self {
        case .damaged: "This file is damaged, or is not what its name says."
        case .protected: "This file is locked, with copy protection or a password. Pocket Reader cannot open it."
        case .scanned: "This PDF has pictures of pages, not text. Pocket Reader cannot read it."
        case .empty: "There is no text in it."
        case .unsupported: "Pocket Reader opens PDF, EPUB, text and Markdown files."
        }
    }
}

/// Reads the text of an EPUB in reading order.
public enum EPUB {
    public struct Contents {
        public var title: String?
        public var author: String?
        /// Already cleaned, see `Book.clean`; the chapters point into it.
        public var text: String
        public var chapters: [Chapter]
        /// The image file of the cover.
        public var cover: Data?
        /// Headings, lists, quotes, emphasis, figures and notes of `text`, and where reading starts. See `Structure`.
        public var structure = Structure()
        /// The image files the figures point to, by `Figure.asset`, as they are in the book.
        public var assets: [String: Data] = [:]
        /// Vector-only SVG pictures that have no stored form and are left out.
        public var vectorImagesSkipped = 0
    }

    public static func read(_ url: URL) throws -> Contents {
        guard let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil) else { throw ImportError.damaged }
        func bytes(_ path: String) -> Data? {
            guard let entry = archive[path] else { return nil }
            var data = Data()
            return (try? archive.extract(entry) { data.append($0) }) == nil ? nil : data
        }
        func file(_ path: String) -> String? {
            guard let data = bytes(path) else { return nil }
            return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) ?? String(data: data, encoding: .isoLatin1)
        }
        // Fonts may be scrambled without any copy protection; encrypted pages mean the book is protected.
        if file("META-INF/encryption.xml")?.matches(#"CipherReference[^>]+URI="[^"]+\.x?html?""#, .caseInsensitive) == true {
            throw ImportError.protected
        }
        guard let container = file("META-INF/container.xml"), let root = container.tags("rootfile").first?.attribute("full-path"),
              let opf = file(root) else { throw ImportError.damaged }

        let folder = folder(of: root)
        func path(_ href: String, in folder: String) -> String { resolve(folder + (href.removingPercentEncoding ?? href)) }
        struct Item { var id: String, path: String, type: String, properties: [String] }
        let items = opf.tags("item").compactMap { tag -> Item? in
            guard let id = tag.attribute("id"), let href = tag.attribute("href") else { return nil }
            return Item(id: id, path: path(href.components(separatedBy: "#")[0], in: folder), type: tag.attribute("media-type") ?? "",
                        properties: tag.attribute("properties")?.components(separatedBy: " ") ?? [])
        }
        let navigation = items.first { $0.properties.contains("nav") }

        // The table of contents: the EPUB 3 page, else the older NCX file.
        var entries: [Entry] = []
        if let navigation, let html = file(navigation.path) { entries = Self.entries(nav: html).map { $0.resolved { path($0, in: Self.folder(of: navigation.path)) } } }
        if entries.isEmpty, let ncx = items.first(where: { $0.type == "application/x-dtbncx+xml" }), let xml = file(ncx.path) {
            entries = Self.entries(ncx: xml).map { $0.resolved { path($0, in: Self.folder(of: ncx.path)) } }
        }

        // Where reading begins: the body-matter landmark of the book.
        var landmark: Entry?
        if let navigation, let html = file(navigation.path) {
            landmark = Self.bodyMatter(nav: html)?.resolved { path($0, in: Self.folder(of: navigation.path)) }
        }
        if landmark == nil, let reference = opf.tags("reference").first(where: { ["text", "bodymatter"].contains($0.attribute("type")?.lowercased() ?? "") }),
           let href = reference.attribute("href") {
            landmark = Entry(title: "Start", href: href, level: 0)?.resolved { path($0, in: folder) }
        }

        // Pages in reading order. A first pass finds the links that point at notes, so their bodies can leave the text.
        let order = opf.tags("itemref").filter { $0.attribute("linear") != "no" }.compactMap { ref in
            ref.attribute("idref").flatMap { id in items.first { $0.id == id && $0.id != navigation?.id } }
        }
        let resolveHref: (String, String) -> String = { href, page in path(href.components(separatedBy: "#")[0], in: Self.folder(of: page)) }
        var targets = Set<String>()
        for item in order where !item.type.hasPrefix("image/") {
            if let html = file(item.path) { targets.formUnion(HTMLReader.noteTargets(HTMLTokenizer.tokens(html), page: item.path, resolve: resolveHref)) }
        }
        var wanted = Set(entries.compactMap { entry in entry.anchor.map { "\(entry.file)#\($0)" } })
        if let landmark, let anchor = landmark.anchor { wanted.insert("\(landmark.file)#\(anchor)") }

        let reader = HTMLReader(wanted: wanted, noteTargets: targets, resolve: resolveHref, loadImage: bytes)
        var starts: [String: Int] = [:]
        for item in order {
            if starts[item.path] == nil { starts[item.path] = reader.builder.nextStart }
            if item.type.hasPrefix("image/") {
                reader.read([.start("img", ["src": (item.path as NSString).lastPathComponent], selfClosing: true)], page: item.path)
            } else if let html = file(item.path) {
                reader.read(HTMLTokenizer.tokens(html), page: item.path)
            }
        }
        for (key, offset) in reader.anchors { starts[key] = offset }
        let (text, built) = reader.builder.finish()
        var structure = built
        let length = text.utf16.count
        let chapters = entries.compactMap { entry -> Chapter? in
            guard let start = entry.anchor.flatMap({ starts["\(entry.file)#\($0)"] }) ?? starts[entry.file], start <= length else { return nil }
            return Chapter(title: entry.title, start: start, level: entry.level)
        }
        // Reading starts at the landmark, else after a Project Gutenberg licence header; front matter stays above.
        var begin = landmark.flatMap { entry in entry.anchor.flatMap { starts["\(entry.file)#\($0)"] } ?? starts[entry.file] }
        if begin == nil, let marker = (text as NSString).range(of: "*** START OF", options: [], range: NSRange(location: 0, length: min(length, 20_000))).location as Int?, marker != NSNotFound {
            begin = (text as NSString).range(of: "\n", range: NSRange(location: marker, length: length - marker)).upperBound
        }
        if let begin, begin > 0, begin < length { structure.start = begin }

        let coverID = opf.tags("meta").first { $0.attribute("name") == "cover" }?.attribute("content")
        let images = items.filter { $0.type.hasPrefix("image/") && !$0.type.contains("svg") }
        let cover = images.first { $0.properties.contains("cover-image") } ?? images.first { $0.id == coverID }
            ?? images.first { ($0.id + $0.path).lowercased().contains("cover") }
        func meta(_ name: String) -> String? {
            opf.first(#"<dc:\#(name)\b[^>]*>([\s\S]*?)</dc:\#(name)>"#).map { Book.clean(Entities.decode($0)) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        return Contents(title: meta("title"), author: meta("creator"), text: text,
                        chapters: chapters.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element),
                        cover: cover.flatMap { bytes($0.path) }, structure: structure.validated(for: Book(text)),
                        assets: reader.assets, vectorImagesSkipped: reader.vectorImagesSkipped)
    }

    /// One line of the table of contents: the file it points to, and the place in that file.
    private struct Entry {
        var title: String, file: String, anchor: String?, level: Int

        init?(title: String, href: String, level: Int) {
            self.title = Book.clean(Entities.decode(title.replacing("<[^>]+>", with: " "))).replacingOccurrences(of: "\n", with: " ")
            let parts = href.components(separatedBy: "#")
            file = parts[0]
            anchor = parts.count > 1 && !parts[1].isEmpty ? parts[1].removingPercentEncoding ?? parts[1] : nil
            self.level = min(max(level, 0), 1)
            if self.title.isEmpty || file.isEmpty { return nil }
        }

        func resolved(_ path: (String) -> String) -> Entry { var out = self; out.file = path(file); return out }
    }

    private static func entries(nav html: String) -> [Entry] {
        guard let toc = html.first(#"<nav\b[^>]*type\s*=\s*["'][^"']*\btoc\b[^>]*>([\s\S]*?)</nav>"#) ?? html.first(#"<nav\b[^>]*>([\s\S]*?)</nav>"#) else { return [] }
        var level = -1, out: [Entry] = []
        for part in toc.all(#"<ol\b|</ol>|<a\b[^>]*>[\s\S]*?</a>"#) {
            if part.hasPrefix("</") { level -= 1 } else if part.lowercased().hasPrefix("<ol") { level += 1 } else if let href = part.attribute("href"),
                let entry = Entry(title: part, href: href, level: level) { out.append(entry) }
        }
        return out
    }

    /// The target of the `bodymatter` entry in the landmarks of a navigation document.
    private static func bodyMatter(nav html: String) -> Entry? {
        guard let landmarks = html.first(#"<nav\b[^>]*type\s*=\s*["'][^"']*\blandmarks\b[^>]*>([\s\S]*?)</nav>"#) else { return nil }
        for link in landmarks.all(#"<a\b[^>]*>"#) where link.attribute("epub:type")?.components(separatedBy: " ").contains("bodymatter") == true {
            if let href = link.attribute("href"), let entry = Entry(title: "Start", href: href, level: 0) { return entry }
        }
        return nil
    }

    private static func entries(ncx xml: String) -> [Entry] {
        var level = -1, title = "", out: [Entry] = []
        for part in xml.all(#"<(?:\w+:)?navPoint\b|</(?:\w+:)?navPoint>|<(?:\w+:)?text\b[^>]*>[\s\S]*?</(?:\w+:)?text>|<(?:\w+:)?content\b[^>]*>"#) {
            if let src = part.attribute("src") {
                if level >= 0, let entry = Entry(title: title, href: src, level: level) { out.append(entry) }
            } else if part.contains("navPoint") { level += part.hasPrefix("</") ? -1 : 1 } else { title = part }
        }
        return out
    }

    private static func folder(of path: String) -> String {
        path.contains("/") ? path.components(separatedBy: "/").dropLast().joined(separator: "/") + "/" : ""
    }

    private static func resolve(_ path: String) -> String {
        var out: [Substring] = []
        for part in path.split(separator: "/") where part != "." { if part == ".." { _ = out.popLast() } else { out.append(part) } }
        return out.joined(separator: "/")
    }
}

private extension String {
    /// The opening tags with this name, with or without a namespace.
    func tags(_ name: String) -> [String] {
        let pattern = try! NSRegularExpression(pattern: "<(?:\\w+:)?\(name)\\b[^>]*>", options: .caseInsensitive)
        return pattern.matches(in: self, range: NSRange(startIndex..., in: self)).map { (self as NSString).substring(with: $0.range) }
    }
    func attribute(_ name: String) -> String? {
        (first("\\s\(name)\\s*=\\s*\"([^\"]*)\"") ?? first("\\s\(name)\\s*=\\s*'([^']*)'")).map(Entities.decode)
    }
    func all(_ pattern: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        return regex.matches(in: self, range: NSRange(startIndex..., in: self)).map { (self as NSString).substring(with: $0.range) }
    }
    func first(_ pattern: String) -> String? {
        let regex = try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        return regex.firstMatch(in: self, range: NSRange(startIndex..., in: self)).map { (self as NSString).substring(with: $0.range(at: 1)) }
    }
}
