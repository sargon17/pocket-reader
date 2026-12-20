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
        let pages = Dictionary(items.filter { $0.id != navigation?.id }.map { ($0.id, $0.path) }, uniquingKeysWith: { $1 })

        // The table of contents: the EPUB 3 page, else the older NCX file.
        var entries: [Entry] = []
        if let navigation, let html = file(navigation.path) { entries = Self.entries(nav: html).map { $0.resolved { path($0, in: Self.folder(of: navigation.path)) } } }
        if entries.isEmpty, let ncx = items.first(where: { $0.type == "application/x-dtbncx+xml" }), let xml = file(ncx.path) {
            entries = Self.entries(ncx: xml).map { $0.resolved { path($0, in: Self.folder(of: ncx.path)) } }
        }
        let anchors = Dictionary(grouping: entries.filter { $0.anchor != nil }, by: \.file).mapValues { Set($0.compactMap(\.anchor)) }

        var text: [String] = [], length = 0, starts: [String: Int] = [:]
        for ref in opf.tags("itemref") where ref.attribute("linear") != "no" {
            guard let page = ref.attribute("idref").flatMap({ pages[$0] }), let html = file(page) else { continue }
            let clean = Book.clean(HTMLText.text(html))
            if starts[page] == nil { starts[page] = length }
            if let wanted = anchors[page] {
                for (anchor, place) in HTMLText.places(of: wanted, in: html, text: clean) { starts["\(page)#\(anchor)"] = length + place }
            }
            guard !clean.isEmpty else { continue }
            text.append(clean)
            length += clean.utf16.count + 1
        }
        let chapters = entries.compactMap { entry -> Chapter? in
            guard let start = entry.anchor.flatMap({ starts["\(entry.file)#\($0)"] }) ?? starts[entry.file], start < length else { return nil }
            return Chapter(title: entry.title, start: start, level: entry.level)
        }

        let coverID = opf.tags("meta").first { $0.attribute("name") == "cover" }?.attribute("content")
        let images = items.filter { $0.type.hasPrefix("image/") && !$0.type.contains("svg") }
        let cover = images.first { $0.properties.contains("cover-image") } ?? images.first { $0.id == coverID }
            ?? images.first { ($0.id + $0.path).lowercased().contains("cover") }
        func meta(_ name: String) -> String? {
            opf.first(#"<dc:\#(name)\b[^>]*>([\s\S]*?)</dc:\#(name)>"#).map { Book.clean(Entities.decode($0)) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        return Contents(title: meta("title"), author: meta("creator"), text: text.joined(separator: "\n"),
                        chapters: chapters.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element),
                        cover: cover.flatMap { bytes($0.path) })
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

enum HTMLText {
    private static let blocks = "address|article|aside|blockquote|br|caption|dd|div|dl|dt|figcaption|figure|footer|h[1-6]|header|hr|li|main|ol|p|pre|section|table|tr|ul"

    /// The readable text of a page, one block per line. Note markers are dropped: read aloud they are noise.
    static func text(_ html: String) -> String {
        Entities.decode(html
            .replacing(#"<!--[\s\S]*?-->|<(head|script|style|svg|math)\b[\s\S]*?</\1>"#, with: "", options: .caseInsensitive)
            .replacing(#"<a\b[^>]*epub:type="[^"]*noteref[^"]*"[^>]*>[\s\S]*?</a>"#, with: "", options: .caseInsensitive)
            .replacing(#"<sup\b[^>]*>(?:\s|<[^>]+>)*[\[(]?[\d*†‡]+[\])]?(?:\s|<[^>]+>)*</sup>"#, with: "", options: .caseInsensitive)
            .replacing(#"\s+"#, with: " ")
            .replacing("</?(?:\(blocks))\\b[^>]*>", with: "\n", options: .caseInsensitive)
            .replacing(#"</t[dh]>"#, with: " ", options: .caseInsensitive)
            .replacing("<[^>]+>", with: ""))
    }

    /// Where the paragraphs with these ids start in `text`, the cleaned text of the page. A private-use character
    /// marks each id in a copy of the page; only the number of paragraphs before it counts, so `text` itself stays as it is.
    static func places(of ids: Set<String>, in html: String, text: String) -> [String: Int] {
        let tag = try! NSRegularExpression(pattern: #"<[^>]+\s(?:id|name)\s*=\s*["']([^"']+)["'][^>]*>"#, options: .caseInsensitive)
        let ns = html as NSString, marked = NSMutableString(string: html)
        var found: [String] = [], inserted = 0
        for match in tag.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let id = Entities.decode(ns.substring(with: match.range(at: 1)))
            guard ids.contains(id), !found.contains(id) else { continue }
            marked.insert("\u{E000}", at: match.range.upperBound + inserted)
            found.append(id)
            inserted += 1
        }
        guard !found.isEmpty else { return [:] }
        let starts = Book(text).paragraphs.map(\.start)
        var out: [String: Int] = [:], paragraph = 0, next = 0
        for line in Book.clean(self.text(marked as String)).split(separator: "\n") {
            let parts = line.split(separator: "\u{E000}", omittingEmptySubsequences: false).map { $0.contains { !$0.isWhitespace } }
            for i in parts.indices.dropFirst() where next < found.count {
                // Nothing after the mark in its paragraph: it belongs to the next one.
                let at = paragraph + (parts[i...].contains(true) ? 0 : parts.contains(true) ? 1 : 0)
                if at < starts.count { out[found[next]] = starts[at] }
                next += 1
            }
            if parts.contains(true) { paragraph += 1 }
        }
        return next == found.count ? out : [:]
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
