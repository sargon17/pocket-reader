import Foundation

/// Markdown read into the spoken string and its `Structure`: what a person would read aloud, without the marks.
/// Headings, lists, quotes, code blocks, emphasis, local images and footnotes keep their place in the sidecar.
public enum Markdown {
    public struct Document {
        public var text: String
        /// Headings, as chapters.
        public var chapters: [Chapter]
        public var structure: Structure
        /// The image files the figures point to, by `Figure.asset`.
        public var assets: [String: Data]
        /// Images that could not be read: remote addresses, and files `image` returned nil for. They leave no trace in the text.
        public var imagesSkipped: Int
    }

    public static func text(_ markdown: String) -> String { parse(markdown).text }

    /// The text, cleaned, with its headings as chapters.
    public static func read(_ markdown: String) -> (text: String, chapters: [Chapter]) {
        let document = parse(markdown)
        return (document.text, document.chapters)
    }

    /// `image` returns the bytes of a local image given its path as written in the file (percent-decoded), or nil.
    public static func parse(_ markdown: String, image: ((String) -> Data?)? = nil) -> Document {
        let reader = MarkdownReader(image: image)
        reader.read(markdown)
        return reader.document()
    }
}

private final class MarkdownReader {
    var builder = StructureBuilder()
    private let image: ((String) -> Data?)?
    private var store = AssetStore()
    private var skipped = 0
    private var headings: [(title: String, start: Int, level: Int)] = []
    private var labels: [String: String] = [:]

    init(image: ((String) -> Data?)?) { self.image = image }

    func document() -> Markdown.Document {
        let top = headings.map(\.level).min() ?? 1
        let chapters = headings.map { Chapter(title: $0.title, start: $0.start, level: min($0.level - top, 1)) }
        let (text, structure) = builder.finish()
        return Markdown.Document(text: text, chapters: chapters, structure: structure.validated(for: Book(text)), assets: store.files, imagesSkipped: skipped)
    }

    // MARK: Blocks

    private struct ListLevel { var indent: Int, content: Int, ordered: Bool, counter: Int }
    private struct Pending { var context: StructureBuilder.Context, fresh: Bool, number: Int? }

    private var paragraph: [String] = []
    private var pending = Pending(context: .init(), fresh: false, number: nil)
    private var lists: [ListLevel] = []
    private var quote = 0
    private var fence: (marker: Character, count: Int)?
    private var table = false

    func read(_ markdown: String) {
        let source = markdown.replacing("\r\n?", with: "\n")
            .replacing(#"\A---\n[\s\S]*?\n---\n"#, with: "")
            .replacing(#"<!--[\s\S]*?-->"#, with: "")
        let lines = source.components(separatedBy: "\n")
        var i = 0, blank = true
        while i < lines.count {
            var line = lines[i].replacingOccurrences(of: "\t", with: "    ")
            i += 1
            if let open = fence {
                let trimmed = line.drop { $0 == " " }
                if trimmed.first == open.marker, trimmed.prefix(while: { $0 == open.marker }).count >= open.count, trimmed.drop(while: { $0 == open.marker }).allSatisfy({ $0 == " " }) {
                    fence = nil
                } else if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                    builder.context = .init(kind: .code, level: 0, quote: quote)
                    builder.add(Self.unquoted(line).text)
                    builder.flush()
                }
                continue
            }
            let (stripped, depth) = Self.unquoted(line)
            line = stripped
            if depth != quote { flushParagraph(); lists = []; table = false }
            quote = depth
            if line.trimmingCharacters(in: .whitespaces).isEmpty { flushParagraph(); blank = true; table = false; continue }
            defer { blank = false }
            let indent = line.prefix { $0 == " " }.count
            let body = String(line.dropFirst(indent))

            if let match = body.firstMatch(#"^(`{3,}|~{3,})"#) {
                flushParagraph()
                fence = (match.first!, match.count)
                continue
            }
            if let footnote = body.captures(#"^\[\^([^\]]+)\]:\s*(.*)$"#), indent < 4 {
                flushParagraph()
                var text = [footnote[1]]
                while i < lines.count {
                    let next = lines[i].replacingOccurrences(of: "\t", with: "    ")
                    let nextIndent = next.prefix { $0 == " " }.count
                    if next.trimmingCharacters(in: .whitespaces).isEmpty {
                        guard i + 1 < lines.count, lines[i + 1].hasPrefix("    ") || lines[i + 1].hasPrefix("\t") else { break }
                    } else if nextIndent < 2, Self.startsBlock(next) { break }
                    text.append(next.trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                builder.setNote(body: plain(text.joined(separator: " ")), for: footnote[0])
                continue
            }
            if body.firstMatch(#"^\[[^\]]+\]:\s+\S+"#) != nil { continue }
            if !paragraph.isEmpty, indent < 4, let under = body.captures(#"^(=+|-+)\s*$"#) {
                let level = under[0].hasPrefix("=") ? 1 : 2
                heading(paragraph.joined(separator: " "), level: level)
                paragraph = []
                continue
            }
            if body.firstMatch(#"^([-*_])(\s*\1){2,}\s*$"#) != nil {
                flushParagraph(); lists = []
                continue
            }
            if let atx = body.captures(#"^(#{1,6})(?:\s+(.*?))?(?:\s+#+)?\s*$"#), indent < 4 {
                flushParagraph(); lists = []
                heading(atx[1], level: atx[0].count)
                continue
            }
            if let list = body.captures(#"^([-*+]|\d{1,9}[.)])\s+(?:\[[ xX]\]\s+)?(.*)$"#) ?? (body.captures(#"^([-*+]|\d{1,9}[.)])$"#).map { [$0[0], ""] }) {
                flushParagraph()
                let marker = list[0], ordered = marker.first!.isNumber
                while let last = lists.last, last.indent > indent { lists.removeLast() }
                if let last = lists.last, last.indent == indent, last.ordered == ordered {
                    lists[lists.count - 1].counter += 1
                } else {
                    // A bullet list right after a numbered one at the same indent is a new list at the same depth, not a nested one.
                    if lists.last?.indent == indent { lists.removeLast() }
                    lists.append(ListLevel(indent: indent, content: indent + marker.count + 1, ordered: ordered, counter: Int(marker.dropLast()) ?? 0))
                }
                let level = lists.last!
                lists[lists.count - 1].content = indent + marker.count + 1
                pending = Pending(context: .init(kind: .listItem, level: lists.count, quote: quote), fresh: true, number: ordered ? level.counter : nil)
                paragraph = [list[1]]
                table = false
                continue
            }
            if body.contains("|"), body.hasPrefix("|") || table || (i < lines.count && Self.isSeparator(lines[i])) {
                flushParagraph()
                table = true
                if !Self.isSeparator(body) {
                    let cells = body.split(separator: "|", omittingEmptySubsequences: true).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    builder.context = .init(kind: .paragraph, level: 0, quote: quote)
                    for cell in cells { inline(Array(cell)); builder.add(" ") }
                    builder.flush()
                }
                continue
            }
            table = false
            if paragraph.isEmpty {
                if blank, let k = lists.lastIndex(where: { $0.content <= indent }) {
                    // A second paragraph inside a list item.
                    lists.removeLast(lists.count - 1 - k)
                    pending = Pending(context: .init(kind: .listItem, level: k + 1, quote: quote), fresh: false, number: nil)
                } else {
                    lists = []
                    pending = Pending(context: .init(kind: .paragraph, level: 0, quote: quote), fresh: false, number: nil)
                }
            }
            paragraph.append(body)
        }
        flushParagraph()
    }

    private func flushParagraph() {
        guard !paragraph.isEmpty else { return }
        let text = paragraph.joined(separator: " ")
        paragraph = []
        builder.context = pending.context
        builder.freshItem = pending.fresh
        builder.itemNumber = pending.number
        pending = Pending(context: .init(kind: .paragraph, level: 0, quote: quote), fresh: false, number: nil)
        inline(Array(text))
        builder.flush()
    }

    private func heading(_ text: String, level: Int) {
        builder.context = .init(kind: .heading, level: level, quote: quote)
        let start = builder.nextStart
        inline(Array(text))
        builder.flush()
        if builder.lastLineStart == start, !builder.lastLine.isEmpty { headings.append((builder.lastLine, start, level)) }
        pending = Pending(context: .init(kind: .paragraph, level: 0, quote: quote), fresh: false, number: nil)
    }

    /// The text of Markdown with its marks gone, in one line.
    private func plain(_ markdown: String) -> String {
        let saved = builder
        builder = StructureBuilder()
        inline(Array(markdown))
        let text = builder.finish().text.replacingOccurrences(of: "\n", with: " ")
        builder = saved
        return text
    }

    private static func unquoted(_ line: String) -> (text: String, depth: Int) {
        var rest = Substring(line), depth = 0
        while true {
            let trimmed = rest.drop { $0 == " " }
            guard rest.count - trimmed.count < 4, trimmed.first == ">" else { break }
            rest = trimmed.dropFirst()
            if rest.first == " " { rest = rest.dropFirst() }
            depth += 1
        }
        return (String(rest), depth)
    }

    private static func isSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        return t.contains("-") && t.contains("|") && t.allSatisfy { "|-: ".contains($0) }
    }

    /// A line that begins a block of its own, so a footnote text does not run on into it.
    private static func startsBlock(_ line: String) -> Bool {
        line.firstMatch(#"^\s*(#{1,6}\s|[-*+]\s|\d+[.)]\s|>|```|~~~|\[\^[^\]]+\]:)"#) != nil
    }

    // MARK: Inline

    private func inline(_ s: [Character]) {
        var literal = ""
        var i = 0
        func emit() { if !literal.isEmpty { builder.add(literal); literal = "" } }
        while i < s.count {
            let c = s[i]
            switch c {
            case "\\" where i + 1 < s.count && (s[i + 1].isPunctuation || s[i + 1].isSymbol):
                literal.append(s[i + 1]); i += 2; continue
            case "`":
                let n = s[i...].prefix { $0 == "`" }.count
                if let close = Self.find(String(repeating: "`", count: n), in: s, from: i + n, exactly: true) {
                    emit()
                    let code = String(s[(i + n)..<close])
                    let saved = builder.style
                    builder.style.insert(.code)
                    builder.add(code.count > 1 && code.hasPrefix(" ") && code.hasSuffix(" ") ? String(code.dropFirst().dropLast()) : code)
                    builder.style = saved
                    i = close + n
                    continue
                }
                literal += String(repeating: "`", count: n); i += n; continue
            case "!" where i + 1 < s.count && s[i + 1] == "[":
                if let close = Self.matching("[", "]", in: s, from: i + 1), close + 1 < s.count, s[close + 1] == "(", let end = Self.matching("(", ")", in: s, from: close + 1) {
                    emit()
                    figure(String(s[(close + 2)..<end]))
                    i = end + 1
                    continue
                }
            case "[":
                if i + 1 < s.count, s[i + 1] == "^", let close = s[i...].firstIndex(of: "]") {
                    emit()
                    let id = String(s[(i + 2)..<close])
                    if labels[id] == nil { labels[id] = String(labels.count + 1) }
                    builder.addNoteReference(label: labels[id]!, key: id)
                    i = close + 1
                    continue
                }
                if let close = Self.matching("[", "]", in: s, from: i) {
                    if close + 1 < s.count, s[close + 1] == "(", let end = Self.matching("(", ")", in: s, from: close + 1) {
                        emit(); inline(Array(s[(i + 1)..<close])); i = end + 1; continue
                    }
                    if close + 1 < s.count, s[close + 1] == "[", let end = s[(close + 1)...].firstIndex(of: "]") {
                        emit(); inline(Array(s[(i + 1)..<close])); i = end + 1; continue
                    }
                }
            case "<":
                if let close = s[i...].firstIndex(of: ">"), close > i + 1 {
                    let inner = String(s[(i + 1)..<close])
                    if inner.range(of: #"^(https?:|mailto:)\S+$"#, options: .regularExpression) != nil { literal += inner; i = close + 1; continue }
                    if inner.range(of: #"^/?[A-Za-z][^<]*$"#, options: .regularExpression) != nil {
                        if inner.lowercased().hasPrefix("br") { literal += " " }
                        i = close + 1
                        continue
                    }
                }
            case "~" where i + 1 < s.count && s[i + 1] == "~":
                if let close = Self.find("~~", in: s, from: i + 2, exactly: true) { emit(); inline(Array(s[(i + 2)..<close])); i = close + 2; continue }
            case "*", "_":
                let n = s[i...].prefix { $0 == c }.count
                let before = i > 0 ? s[i - 1] : " ", after = i + n < s.count ? s[i + n] : " "
                if !after.isWhitespace, c == "*" || !(before.isLetter || before.isNumber) {
                    var matched = false
                    for k in stride(from: min(n, 3), through: 1, by: -1) {
                        guard let close = Self.closer(c, k, in: s, from: i + n) else { continue }
                        emit()
                        let saved = builder.style
                        builder.style.formUnion(k == 1 ? .italic : k == 2 ? .bold : [.bold, .italic])
                        inline(Array(s[(i + k)..<close]))
                        builder.style = saved
                        i = close + k
                        matched = true
                        break
                    }
                    if matched { continue }
                }
                literal += String(repeating: c, count: n); i += n; continue
            default: break
            }
            literal.append(c)
            i += 1
        }
        emit()
    }

    private func figure(_ target: String) {
        // `![alt](path "title")`: the alt text is silent, so only the path matters.
        var path = target.trimmingCharacters(in: .whitespaces)
        if path.hasPrefix("<"), let close = path.firstIndex(of: ">") { path = String(path[path.index(after: path.startIndex)..<close]) }
        else if let space = path.firstIndex(of: " ") { path = String(path[..<space]) }
        guard !path.isEmpty else { return }
        guard let name = asset(path) else { skipped += 1; return }
        builder.addFigure(asset: name, alt: nil)
    }

    private func asset(_ path: String) -> String? {
        if path.hasPrefix("data:") { return store.inline(path) }
        guard !path.contains("://"), !path.hasPrefix("//"), let image else { return nil }
        let decoded = path.removingPercentEncoding ?? path
        if let known = store.name(ofPath: decoded) { return known }
        guard !decoded.lowercased().hasSuffix(".svg"), let data = image(decoded), !data.isEmpty else { return nil }
        return store.add(data, path: decoded)
    }

    // MARK: Scanning

    /// The index of the `close` that matches the `open` at `from`, counting nesting, skipping escapes and code spans.
    private static func matching(_ open: Character, _ close: Character, in s: [Character], from: Int) -> Int? {
        var depth = 0, i = from
        while i < s.count {
            if s[i] == "\\" { i += 2; continue }
            if s[i] == "`", let end = find("`", in: s, from: i + 1, exactly: true) { i = end + 1; continue }
            if s[i] == open { depth += 1 } else if s[i] == close { depth -= 1; if depth == 0 { return i } }
            i += 1
        }
        return nil
    }

    /// The first place from `from` where `needle` stands, as a whole run when `exactly`.
    private static func find(_ needle: String, in s: [Character], from: Int, exactly: Bool) -> Int? {
        let n = Array(needle)
        var i = from
        while i + n.count <= s.count {
            if s[i] == "\\" { i += 2; continue }
            if Array(s[i..<(i + n.count)]) == n, !exactly || ((i + n.count >= s.count || s[i + n.count] != n[0]) && (i == from || s[i - 1] != n[0])) { return i }
            i += 1
        }
        return nil
    }

    /// The start of the run of `k` marks (`*` or `_`) that closes emphasis opened before `from`.
    private static func closer(_ mark: Character, _ k: Int, in s: [Character], from: Int) -> Int? {
        var i = from
        while i < s.count {
            if s[i] == "\\" { i += 2; continue }
            if s[i] == "`", let end = find("`", in: s, from: i + 1, exactly: true) { i = end + 1; continue }
            if s[i] == mark {
                let n = s[i...].prefix { $0 == mark }.count
                let before = s[i - 1], after = i + n < s.count ? s[i + n] : " "
                let fits = k == 3 ? n >= 3 : n == k
                if fits, !before.isWhitespace, mark == "*" || !(after.isLetter || after.isNumber), i > from { return i }
                i += n
                continue
            }
            i += 1
        }
        return nil
    }
}

private extension String {
    /// The text matched at the start, or nil.
    func firstMatch(_ pattern: String) -> String? {
        range(of: pattern, options: .regularExpression).map { String(self[$0]) }
    }

    /// The capture groups of the first match, or nil.
    func captures(_ pattern: String) -> [String]? {
        guard let match = RegexCache.shared.get(pattern, ci: false).firstMatch(in: self, range: NSRange(startIndex..., in: self)) else { return nil }
        return (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: self).map { String(self[$0]) } ?? "" }
    }
}
