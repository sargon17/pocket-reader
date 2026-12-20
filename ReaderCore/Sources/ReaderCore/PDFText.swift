import Foundation

/// Turns the lines of PDF pages into paragraphs: drops page numbers and running headers, rejoins lines and
/// hyphenated words, and joins a sentence that continues on the next page.
public enum PDFText {
    /// The text, already cleaned (see `Book.clean`), and where each page starts in it.
    public static func read(pages: [String]) -> (text: String, starts: [Int]) {
        let pages = pages.map { page in
            page.components(separatedBy: .newlines).map { $0.replacing(#"\s+"#, with: " ").trimmingCharacters(in: .whitespaces) }
        }
        func edges(_ page: [String]) -> Set<String> {
            let full = page.filter { !$0.isEmpty }
            return Set(full.prefix(2) + full.suffix(2))
        }
        func key(_ line: String) -> String { line.replacing(#"\d+"#, with: "#").lowercased() }

        var seen: [String: Int] = [:]
        for page in pages { for k in Set(edges(page).map(key)) { seen[k, default: 0] += 1 } }
        let repeats = max(3, pages.count / 10)
        let kept = pages.map { page in
            let edges = edges(page)
            return page.filter { line in
                !edges.contains(line) || !(line.matches(#"^[-–—\s]*(page\s+)?(\d+|[ivxlc]+)[-–—\s]*$"#, .caseInsensitive) || seen[key(line)]! >= repeats)
            }
        }

        let widths = kept.joined().lazy.filter { !$0.isEmpty }.map(\.count).sorted()
        let full = widths.isEmpty ? 0 : widths[widths.count * 7 / 10] // a normal full line
        let compounds = Set(kept.joined().flatMap { $0.lowercased().split(separator: " ") }.filter { $0.dropLast().contains("-") }
            .map { $0.trimmingCharacters(in: .punctuationCharacters) })

        var out: [String] = [], current = "", last = "", written = 0, starts: [Int] = []
        func flush() {
            let clean = Book.clean(current)
            if !clean.isEmpty { out.append(clean); written += clean.utf16.count + 1 }
            current = ""; last = ""
        }
        for (page, line) in kept.enumerated().flatMap({ page in page.element.map { (page.offset, $0) } }) {
            let ended = Words.pause(after: last) == .sentence || last.hasSuffix(":")
            let length = last.count * 100
            guard !line.isEmpty else { if ended || length < full * 60 { flush() }; continue }
            // A short last line ends a paragraph; so does a short line before a capital letter (a heading).
            if !current.isEmpty, ended && length < full * 75 || length < full * 60 && line.matches(#"^["“‘(]?[\p{Lu}\p{N}]"#) { flush() }
            // The first line of a page; pages without text start at the same place.
            if starts.count <= page {
                let clean = Book.clean(current), start = written + (clean.isEmpty ? 0 : clean.utf16.count + 1)
                while starts.count <= page { starts.append(start) }
            }
            if current.hasSuffix("-"), line.first?.isLowercase == true, current.dropLast().last?.isLetter == true {
                let head = current.split(separator: " ").last ?? "", tail = line.prefix { $0.isLetter }
                let isCompound = compounds.contains((head + tail).lowercased().trimmingCharacters(in: .punctuationCharacters))
                current = (isCompound ? current : String(current.dropLast())) + line
            } else {
                current += (current.isEmpty ? "" : " ") + line
            }
            last = line
        }
        flush()
        let text = out.joined(separator: "\n")
        while starts.count < pages.count { starts.append(text.utf16.count) }
        return (text, starts)
    }

    /// The outline of a PDF gives only the page, so the title is looked for there: first as a numbered heading ("3.2 Attention"),
    /// which may be joined to the text before it, then at the start of a paragraph. Without a match the chapter starts with its page.
    public static func chapters(_ outline: [(title: String, page: Int, level: Int)], starts: [Int], in book: Book) -> [Chapter] {
        func letters(_ s: String) -> String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }
        let whole = book.paragraphs.map(\.text).joined(separator: "\n") as NSString
        return outline.compactMap { entry -> Chapter? in
            guard starts.indices.contains(entry.page), !book.paragraphs.isEmpty else { return nil }
            let from = min(starts[entry.page], whole.length), to = entry.page + 1 < starts.count ? min(starts[entry.page + 1], whole.length) : whole.length
            let words = entry.title.split(whereSeparator: \.isWhitespace).map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"\s+"#)
            let number = entry.title.first?.isNumber == true ? "" : #"(\d+(\.\d+)*|[IVXLC]+)\.?\s+"#
            var start = from
            if to > from, !words.isEmpty {
                let heading = whole.range(of: #"(?<!\S)"# + number + "(?i:" + words + #")(?!\w)"#, options: .regularExpression, range: NSRange(location: from, length: to - from))
                let title = letters(entry.title)
                let paragraph = book.paragraphs[book.paragraph(at: from)...].prefix { $0.start < to }.first { p in
                    let text = letters(String(p.text.prefix(200)))
                    return p.start >= from && !title.isEmpty && !text.isEmpty && (text.hasPrefix(title) || text.count > 5 && title.hasSuffix(text))
                }
                start = heading.location != NSNotFound ? heading.location : paragraph?.start ?? from
            }
            return Chapter(title: entry.title, start: start, level: min(entry.level, 1))
        }
    }
}

extension String {
    func matches(_ pattern: String, _ options: String.CompareOptions = []) -> Bool {
        range(of: pattern, options: options.union(.regularExpression)) != nil
    }
}
