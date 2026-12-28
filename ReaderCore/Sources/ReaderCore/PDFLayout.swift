import Foundation

/// A stretch of one font inside a PDF line.
public struct PDFSpan: Equatable, Sendable {
    public var text: String
    public var size: Double
    public var bold: Bool

    public init(_ text: String, size: Double, bold: Bool = false) {
        self.text = text
        self.size = size
        self.bold = bold
    }
}

/// One line of a PDF page as the reader app gets it from PDFKit: its text by font, and where it sits.
/// `y` is the top edge measured down from the top of the page. Units are points.
public struct PDFLine: Equatable, Sendable {
    public var spans: [PDFSpan]
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    /// The size most letters have, and whether nearly every letter is bold; worked out once, when the line is made.
    let size: Double
    let isBold: Bool
    public let text: String

    public init(spans: [PDFSpan], x: Double, y: Double, width: Double, height: Double) {
        self.spans = spans
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        text = spans.map(\.text).joined()
        var weight: [Int: Int] = [:]
        var bold = 0, all = 0
        for span in spans {
            let n = span.text.reduce(0) { $0 + ($1.isWhitespace ? 0 : 1) }
            weight[Int((span.size * 4).rounded()), default: 0] += n
            all += n
            if span.bold { bold += n }
        }
        size = Double(weight.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? 0) / 4
        isBold = all > 0 && bold * 100 >= all * 95
    }

    /// A one-font line, for fixtures. The width follows the text unless given.
    public init(_ text: String, size: Double = 10, bold: Bool = false, x: Double = 50, y: Double, width: Double? = nil) {
        self.init(spans: [PDFSpan(text, size: size, bold: bold)], x: x, y: y, width: width ?? Double(text.count) * size * 0.5, height: size * 1.2)
    }

    var bottom: Double { y + height }
    /// Text that runs up the page, as the caption and cells of a sideways table do.
    var vertical: Bool { height > 2.5 * max(width, 1) && text.count >= 4 }
}

/// A raster picture on a page, as a box. `asset` is the name its figure gets.
public struct PDFImage: Equatable, Sendable {
    public var asset: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    /// A table or a framed figure drawn as a picture: its caption usually stands above it, so it may be lower than other pictures.
    public var table: Bool

    public init(asset: String, x: Double, y: Double, width: Double, height: Double, table: Bool = false) {
        self.asset = asset
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.table = table
    }
}

public struct PDFPageLayout: Equatable, Sendable {
    public var width: Double
    public var height: Double
    /// In the order PDFKit reads them.
    public var lines: [PDFLine]
    public var images: [PDFImage]
    public var paths: [PDFPath]

    /// Release drawing details after figure detection, retaining wide backgrounds for boxed prose.
    public mutating func keepBoxBackgrounds() {
        paths = paths.filter { $0.filled && $0.width > width * 0.7 && $0.height > 0.05 * height }
    }

    public init(width: Double, height: Double, lines: [PDFLine], images: [PDFImage] = [], paths: [PDFPath] = []) {
        self.width = width
        self.height = height
        self.lines = lines
        self.images = images
        self.paths = paths
    }
}

// MARK: - Spoken text and structure from the lines

extension PDFText {
    /// Reads the lines of a PDF into the spoken string, its structure and where each page starts.
    ///
    /// Headings come from font size and weight; running heads and page numbers are dropped by place and repetition;
    /// footnotes and the raised numbers of endnotes leave the text (a footnote body found on the page becomes a `Note`);
    /// hyphenated words are joined, missing spaces after punctuation put back and bullets become list items.
    /// Pictures found on a page become figures above the paragraph that follows them.
    public static func build(_ pages: [PDFPageLayout]) -> (text: String, structure: Structure, starts: [Int]) {
        var composer = PDFComposer(pages: pages)
        return composer.run()
    }

    /// Very common English words that a file sometimes runs into the next word ("theTaliban", "inYemen", "NewYork").
    private static let gluedLeft: Set<String> = [
        "the", "an", "of", "in", "on", "at", "by", "for", "to", "from", "with", "into", "onto", "over", "under", "about", "after", "before",
        "between", "through", "during", "against", "among", "than", "and", "or", "but", "nor", "as", "if", "so", "that", "this", "these", "those",
        "which", "who", "whom", "whose", "when", "where", "while", "his", "her", "its", "their", "our", "your", "my", "he", "she", "it", "they",
        "we", "you", "him", "them", "us", "is", "was", "were", "be", "been", "are", "am", "has", "had", "have", "do", "did", "does", "will",
        "would", "could", "should", "can", "may", "might", "must", "shall", "not", "no",
        "new", "world", "united", "north", "south", "east", "west"]

    /// Words in which a capital letter inside is part of the name.
    private static let camelBrands = ["iPhone", "iPad", "iPod", "iMac", "iOS", "iCloud", "YouTube", "PowerPoint", "JavaScript", "LaTeX",
                                       "McLaughlin", "InDesign", "WorldCom", "WorldNet", "OnStar", "HeLa"]

    /// Puts back the space that a file leaves out between two words when it ran them together ("theTaliban", "NewYork").
    /// A small word from `gluedLeft` (lower case, or capitalised at the start of a sentence) that runs into a capitalised word
    /// is cut off it. Words with digits, addresses, camel-case brands and every other capital inside a word are left as they are.
    public static func splitGluedWords(_ text: String) -> String {
        // Most lines have no lower case letter followed by a capital.
        var inside = false
        var before: Character = " "
        for c in text {
            if before.isLowercase, c.isUppercase { inside = true; break }
            before = c
        }
        guard inside else { return text }
        return text.split(separator: " ", omittingEmptySubsequences: false).map { split(token: String($0)) }.joined(separator: " ")
    }

    private static func split(token: String) -> String {
        guard !token.contains(where: \.isNumber), !abbreviationSkip.contains(where: { token.contains($0) }), !camelBrands.contains(where: { token.contains($0) }) else { return token }
        let chars = Array(token)
        var out = ""
        var word = 0   // where the word being read starts
        for i in chars.indices {
            if i > word, chars[i - 1].isLowercase, chars[i].isUppercase, i + 1 < chars.count, chars[i + 1].isLowercase {
                let left = String(chars[word..<i])
                if gluedLeft.contains(left.lowercased()), left.dropFirst().allSatisfy(\.isLowercase) {
                    out += left + " "
                    word = i
                }
            }
            if !chars[i].isLetter { out += String(chars[word...i]); word = i + 1 }
        }
        return out + String(chars[word...])
    }

    private static let abbreviationSkip = ["://", "@", "www.", "\\", "/"]

    /// Puts a space after punctuation that touches the next word ("9:38,the", "way.The"), and leaves
    /// times, decimals, abbreviations, addresses and file names alone.
    public static func repairSpacing(_ text: String) -> String {
        // Most lines have nothing to repair: look for punctuation touching a letter before using patterns.
        var touching = false
        var before: Unicode.Scalar = " "
        for scalar in text.unicodeScalars {
            if ",;:.!?\"”’)".unicodeScalars.contains(before), scalar.properties.isAlphabetic || scalar == "“" { touching = true; break }
            before = scalar
        }
        guard touching else { return text }
        func fix(_ s: String) -> String {
            s.sub(#"([,;])(?=\p{L})"#, "$1 ")
                .sub(#"(?<=[\p{L}\d\)\]])(:)(?=\p{L})(?<!::)"#, "$1 ")
                .sub(#"(?<=[\p{Ll}\d\)\]”’"])([.!?])(?=\p{Lu}\p{Ll})"#, "$1 ")
                .sub(#"([.!?][”’"\)])(?=\p{Lu})"#, "$1 ")
                .sub(#"(?<=\p{Lu}{2})([.!?])(?=\p{Lu}\p{Ll})"#, "$1 ")
                .sub(#"(?<=\.\p{Lu})(\.)(?=\p{Lu}\p{Ll})"#, "$1 ")
                .sub(#"(?<=[\p{L}\d])([,;:.!?])(?=“\p{L})"#, "$1 ")
        }
        guard abbreviationSkip.contains(where: { text.contains($0) }) else { return fix(text) }
        return text.split(separator: " ", omittingEmptySubsequences: false).map { token in
            abbreviationSkip.contains(where: { token.contains($0) }) ? String(token) : fix(String(token))
        }.joined(separator: " ")
    }
}

// MARK: - Title of a PDF

extension PDFText {
    // MARK: title

    private static let fileExtensions = Set(["job", "doc", "docx", "pdf", "indd", "qxd", "qxp", "tex", "dvi", "ps", "rtf", "txt", "pub", "ppt", "pptx", "xls", "xlsx",
                                             "odt", "pmd", "fm", "p65", "wpd", "dtp", "eps", "ai", "pages", "indb", "idml", "tmp", "dot", "htm", "html", "xml", "md"])

    /// Whether a title from the metadata of a PDF is the name of a file or a job and not a title.
    public static func looksLikeFileName(_ title: String?) -> Bool {
        guard let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return true }
        let lower = t.lowercased()
        if lower.hasPrefix("untitled") || lower.hasPrefix("microsoft word -") || lower.hasPrefix("microsoft powerpoint -") { return true }
        if let dot = lower.lastIndex(of: "."), fileExtensions.contains(String(lower[lower.index(after: dot)...])) { return true }
        let visible = t.filter { !$0.isWhitespace }
        return visible.filter(\.isLetter).count * 100 < visible.count * 40
    }

    /// The title to give a PDF: the one in its metadata, unless that is a file or job name; then the first large heading on the
    /// first pages; then the file name.
    public static func title(metadata: String?, layouts: [PDFPageLayout], fallback: String) -> String {
        let clean = metadata?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let clean, !looksLikeFileName(clean) { return clean }
        return headingTitle(layouts) ?? fallback
    }

    /// The identifier an archive prints in the margin ("arXiv:2302.13971v1 [cs.CL] 27 Feb 2023"), often the largest text on page 1.
    static func isArchiveStamp(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespaces).range(of: #"^arXiv:\d{4}\.\d{4,5}"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The largest lines of the first pages when they are clearly larger than the text.
    private static func headingTitle(_ layouts: [PDFPageLayout]) -> String? {
        var weight: [Int: Int] = [:]
        for page in layouts.prefix(12) { for line in page.lines { weight[Int((line.size * 2).rounded()), default: 0] += line.text.count } }
        guard let body = weight.max(by: { ($0.value, $1.key) < ($1.value, $0.key) })?.key.asDouble.map({ $0 / 2 }), body > 0 else { return nil }
        for page in layouts.prefix(3) {
            let candidates = page.lines.filter { $0.size >= 1.5 * body && $0.text.contains(where: \.isLetter) && $0.width < page.width && !isArchiveStamp($0.text) }
            guard let top = candidates.map(\.size).max() else { continue }
            var words: [String] = []
            var last: PDFLine?
            for line in page.lines where abs(line.size - top) < 0.06 * top {
                if let last, line.y - last.bottom > 1.2 * top { break }
                words.append(line.text.trimmingCharacters(in: .whitespaces))
                last = line
            }
            var text = words.joined(separator: " ").split(separator: " ").joined(separator: " ")
            // A title drawn twice in a row (a cover with its shadow): once.
            let parts = text.split(separator: " ")
            if parts.count >= 2, parts.count % 2 == 0, parts[..<(parts.count / 2)] == parts[(parts.count / 2)...] { text = parts[..<(parts.count / 2)].joined(separator: " ") }
            guard text.count >= 3, text.count <= 140 else { continue }
            return capitalized(text)
        }
        return nil
    }

    /// A title set in capitals reads better in capitals and small letters.
    private static func capitalized(_ text: String) -> String {
        let letters = text.filter(\.isLetter)
        guard letters.count >= 4, letters.allSatisfy(\.isUppercase) else { return text }
        let small = Set(["of", "the", "and", "a", "an", "in", "on", "for", "to", "at", "by"])
        return text.split(separator: " ").enumerated().map { index, word in
            let w = word.lowercased()
            return index > 0 && small.contains(w) ? w : w.prefix(1).uppercased() + w.dropFirst()
        }.joined(separator: " ")
    }
}

private extension Int {
    var asDouble: Double? { Double(self) }
}

private enum PDFPiece: Equatable {
    case text(String)
    case note(label: String, key: String)
}

private enum PDFKind: Equatable {
    case body
    case bullet
    /// The class of the heading: its size in quarter points, and whether it is body-sized bold.
    case heading(size: Int, boldBody: Bool)
}

private struct PDFEntry {
    var page: Int
    var index: Int
    var line: PDFLine
    var pieces: [PDFPiece]
    var kind: PDFKind
    /// Left edge of the column the line is in.
    var left: Double
    /// The picture whose caption the line is part of, when the line stands under a small picture.
    var captionOf: Int?
    /// The line begins the caption of a figure or table; `tail` when it goes on the caption above it.
    var isCaption = false
    var tail = false
    /// The line goes on a sentence that a picture (with its caption) interrupted: it is not a new paragraph, whatever the gap above it.
    var resumes = false
    var inBox = false
    var boxTitle = false

    /// The text without note markers, trimmed.
    let plain: String

    init(page: Int, index: Int, line: PDFLine, pieces: [PDFPiece], kind: PDFKind, left: Double) {
        self.page = page
        self.index = index
        self.line = line
        self.pieces = pieces
        self.kind = kind
        self.left = left
        plain = pieces.reduce(into: "") { if case .text(let t) = $1 { $0 += t } }.trimmingCharacters(in: .whitespaces)
    }

    var isHeading: Bool { if case .heading = kind { true } else { false } }
}

private enum PDFRelation: Equatable {
    case paragraph
    case space
    /// The line goes straight on: the hyphen at the end of the first is dropped or kept.
    case glue(dropHyphen: Bool)
}

private struct PDFComposer {
    var pages: [PDFPageLayout]
    var body = 10.0
    var leading = 12.0
    var full = 300.0
    var compounds = Set<String>()
    /// Whether the fonts say anything about weight at all: PDFKit often reports one regular and one bold face, or only regular.
    var boldKnown = false

    init(pages: [PDFPageLayout]) {
        self.pages = pages
        statistics(measuring: false)
        self.pages = pages.map { Self.joined($0, body: body) }
        statistics(measuring: true)
    }

    // MARK: statistics

    private mutating func statistics(measuring: Bool) {
        var sizes: [Int: Int] = [:]
        for page in pages { for line in page.lines where !line.vertical {
            for span in line.spans { sizes[Int((span.size * 2).rounded()), default: 0] += span.text.reduce(0) { $0 + ($1.isWhitespace ? 0 : 1) } }
        } }
        body = Double(sizes.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? 20) / 2
        if body < 1 { body = 10 }
        guard measuring else { return }
        boldKnown = pages.contains { $0.lines.contains { $0.isBold } }
        compounds = []
        var widths: [Double] = [], gaps: [Double] = []
        for page in pages {
            var previous: PDFLine?
            for line in page.lines where !line.vertical {
                guard abs(line.size - body) < 0.07 * body else { previous = nil; continue }
                widths.append(line.width)
                if let p = previous, line.bottom > p.bottom, abs(line.x - p.x) < 4 * body || abs((line.x + line.width) - (p.x + p.width)) < 4 * body {
                    let dy = line.bottom - p.bottom
                    if dy > 0.9 * body, dy < 2.2 * body { gaps.append(dy) }
                }
                previous = line
            }
        }
        widths.sort()
        gaps.sort()
        if !widths.isEmpty { full = widths[widths.count * 85 / 100] }
        leading = gaps.isEmpty ? 1.2 * body : gaps[gaps.count / 2]
        // Words that are written with a hyphen somewhere in the text keep it when a line breaks inside them.
        for page in pages { for line in page.lines where line.text.contains("-") {
            for word in line.text.lowercased().split(separator: " ") where word.dropLast().contains("-") {
                compounds.insert(word.trimmingCharacters(in: .punctuationCharacters))
            }
        } }
    }

    // MARK: classification

    private static let bareNumber = #"^[-–—\s]*(page\s+)?(\d{1,4}|[ivxlc]{1,6}|[IVXLC]{2,6})[-–—\s]*$"#
    private static func key(_ line: PDFLine) -> String {
        line.text.sub(#"\d+"#, "#").sub(#"(?<![\p{L}])[ivxlc]{1,6}(?![\p{L}])"#, "#").sub(#"\s+"#, " ").trimmingCharacters(in: .whitespaces).lowercased()
    }

    private func inBand(_ line: PDFLine, _ page: PDFPageLayout) -> Bool { line.y < 0.1 * page.height || line.bottom > 0.92 * page.height }

    private enum RunningHead: Hashable {
        case wording(String)
        case folio(offset: Int, row: Int)
    }

    /// The right-hand head can change with every section. Its page number still advances
    /// with the PDF page, at the same height and in smaller type.
    private func runningHeads(_ line: PDFLine, page: PDFPageLayout, index: Int) -> [RunningHead] {
        var keys: [RunningHead] = [.wording(Self.key(line))]
        guard line.size < body, line.text.contains(where: \.isLetter) else { return keys }
        let words = line.text.split(whereSeparator: \.isWhitespace)
        guard let first = words.first, let last = words.last, words.count > 1 else { return keys }
        let row = line.y < 0.1 * page.height ? line.y : line.bottom - page.height
        for word in [first, last] {
            guard let n = Self.folioNumber(word) else { continue }
            keys.append(.folio(offset: n - index, row: Int((row * 2 / body).rounded())))
        }
        return keys
    }

    private static func folioNumber(_ word: Substring) -> Int? {
        if word.count <= 4, let n = Int(word), n > 0 { return n }
        // Front matter commonly uses lower-case Roman numerals.
        guard word.count <= 8, String(word).has(#"^(?:xc|xl|l?x{0,3})(?:ix|iv|v?i{0,3})$"#) else { return nil }
        let values: [Character: Int] = ["i": 1, "v": 5, "x": 10, "l": 50, "c": 100]
        var total = 0, previous = 0
        for letter in word.reversed() {
            let value = values[letter] ?? 0
            total += value < previous ? -value : value
            previous = value
        }
        return total
    }

    private func repeatedKeys() -> Set<RunningHead> {
        var seen: [RunningHead: Int] = [:]
        for (index, page) in pages.enumerated() {
            var keys = Set<RunningHead>()
            for line in page.lines where inBand(line, page) && line.size <= 1.15 * body && !line.vertical {
                keys.formUnion(runningHeads(line, page: page, index: index))
            }
            for key in keys { seen[key, default: 0] += 1 }
        }
        let threshold = max(3, min(pages.count / 10, 5))
        return Set(seen.filter { $0.value >= threshold }.keys)
    }

    private static let markerLabel = #"^(\d{1,3}|[*∗†‡§¶]+)$"#
    private static let footnoteStart = #"^([*∗†‡§¶]+\s*|\d{1,3}\s+)\S"#
    private static let bulletStart = #"^[•▪◦‣●·∙■]\s*"#

    static func normalized(label: String) -> String { label.replacingOccurrences(of: "∗", with: "*") }

    /// The text of a line with raised note markers taken out of it.
    private func pieces(of line: PDFLine, page: Int) -> [PDFPiece] {
        let lineSize = line.size
        var out: [PDFPiece] = []
        var current = ""
        func flush() { if !current.isEmpty { out.append(.text(current)); current = "" } }
        func previous() -> Character? {
            if let c = current.last { return c }
            if case .text(let t)? = out.last { return t.last }
            return nil
        }
        for span in line.spans {
            let trimmed = span.text.trimmingCharacters(in: .whitespaces)
            let symbols = trimmed.has(#"^[*∗†‡§¶]+$"#)
            if (span.size < 0.8 * lineSize && trimmed.has(Self.markerLabel) || symbols), let p = previous(), !p.isNumber || symbols {
                while current.last?.isWhitespace == true { current.removeLast() }
                flush()
                let label = Self.normalized(label: trimmed)
                out.append(.note(label: label, key: "\(page)-\(label)"))
                continue
            }
            // A symbol that touches the word before it is a marker, whatever its size.
            var rest = span.text
            while let range = rest.firstRange(#"(?<=[\p{L}\p{P}])[∗†‡§¶]+(?=[\s\p{P}]|$)"#) {
                current += rest[..<range.lowerBound]
                flush()
                let label = Self.normalized(label: String(rest[range]))
                out.append(.note(label: label, key: "\(page)-\(label)"))
                rest = String(rest[range.upperBound...])
            }
            current += rest
        }
        flush()
        return out
    }

    /// A line that is only a bullet, or a small footnote number or symbol.
    private static func lone(_ line: PDFLine, body: Double) -> Bool {
        let text = line.text.trimmingCharacters(in: .whitespaces)
        return text.has(#"^[•▪◦‣●·∙■]$"#) || (line.size < 0.8 * body && text.has(markerLabel))
    }

    /// Whether the line is a heading, and of which size class. `following` are the lines after it in reading order.
    ///
    /// A line larger than the body counts when body text follows it (not the labels of a chart). At body size a heading
    /// has to be marked: bold where the fonts say so; PDFKit often does not, then a short line of its own with space
    /// above it, set like a title or numbered like a section, counts.
    private func headingClass(_ line: PDFLine, text: String, gapAbove: Double?, starts: Bool, following: [PDFLine]) -> PDFKind? {
        let letters = text.filter(\.isLetter).count, digits = text.filter(\.isNumber).count
        guard text.count >= 2, text.count <= 140, letters >= 2, digits * 100 < text.count * 40, !text.hasSuffix(","), !text.hasSuffix(";") else { return nil }
        let size = line.size
        let code = Int((size * 4).rounded())
        let words = text.split(separator: " ")
        let commas = text.filter { $0 == "," }.count
        let aboveGap = gapAbove ?? 0
        let spaced = starts || aboveGap < 0 || aboveGap >= 1.25 * leading

        /// Body text follows, directly or after more lines of this size that are set close together.
        func bodyFollows() -> Bool {
            var previous = line
            for next in following {
                let sameSize = abs(next.size - size) < 0.1 * size, tight = next.bottom - previous.bottom < 1.6 * size
                // A second line of the heading: short, of this size, close.
                let more = sameSize && tight && next.text.count < 25 && !ended(next.text)
                if abs(next.size - body) < 0.1 * body, !more {
                    return next.text.count >= 25 && next.text.filter(\.isNumber).count * 100 < next.text.count * 25 && !PDFFigures.isCaption(next.text)
                }
                guard sameSize, tight else { return false }
                previous = next
            }
            return false
        }
        let numbered = text.has(#"^(\d+(\.\d+)*|[A-Z])\.?\s+\p{Lu}"#) || text.has(#"^(Chapter|Part|Appendix|Section)\s"#, ci: true)

        if size >= (boldKnown ? 1.12 : 1.06) * body {
            if !line.isBold {
                guard spaced, commas <= 1, words.count <= 14, words.count >= 2 || letters >= 5, numbered || bodyFollows() else { return nil }
            }
            return .heading(size: code, boldBody: false)
        }
        guard size >= 0.97 * body, text.count <= 90, words.count <= 12, commas <= 1 else { return nil }
        let upper = text.filter(\.isUppercase).count * 100 >= letters * 85
        if line.isBold || upper && text.has(#"^\d+(\.\d+)*\.?\s"#) {
            guard numbered || starts || aboveGap >= 1.25 * leading else { return nil }
            guard !(upper && !line.isBold && text.has(#"\s\d{1,4}$"#)) else { return nil }
            guard numbered || !text.hasSuffix(".") else { return nil }
            return .heading(size: code, boldBody: true)
        }
        guard !boldKnown, size < 1.06 * body, text.count <= 70, words.count <= 10, line.width < 0.8 * full,
              starts || aboveGap < 0 || aboveGap >= 1.4 * leading, digits * 100 < text.count * 20,
              !".:!?)”\"".contains(text.last!), text.first!.isUppercase || text.first!.isNumber, bodyFollows() else { return nil }
        let long = words.filter { $0.count > 3 }
        guard numbered || (!long.isEmpty && long.filter { $0.first!.isUppercase }.count * 100 >= long.count * 60) else { return nil }
        return .heading(size: code, boldBody: true)
    }

    /// Lines that belong together on one baseline become one: a bullet or a footnote number drawn as a line of its own,
    /// and the cells of a table row.
    private static func joined(_ page: PDFPageLayout, body: Double) -> PDFPageLayout {
        let lines = page.lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        // A bullet or a footnote number drawn as a line of its own goes with the line beside it.
        var merged: [PDFLine] = []
        for line in lines {
            if let last = merged.last, lone(last, body: body), abs((line.y + line.height / 2) - (last.y + last.height / 2)) < 0.8 * max(last.height, line.height), line.x > last.x {
                let label = last.text.trimmingCharacters(in: .whitespaces)
                merged[merged.count - 1] = PDFLine(spans: [PDFSpan(label + " ", size: last.size, bold: false)] + line.spans, x: last.x, y: min(last.y, line.y), width: line.x + line.width - last.x, height: max(last.height, line.height))
            } else { merged.append(line) }
        }
        // Cells of one row of a table come as separate lines on one baseline: they become one line.
        var rows: [PDFLine] = []
        for line in merged {
            if let last = rows.last, !line.vertical, line.x >= last.x + last.width - 1, abs(line.bottom - last.bottom) < 0.3 * max(last.height, line.height),
               abs(line.size - last.size) < 0.15 * last.size {
                rows[rows.count - 1] = PDFLine(spans: last.spans + [PDFSpan(" ", size: last.size)] + line.spans, x: last.x, y: min(last.y, line.y), width: line.x + line.width - last.x, height: max(last.height, line.height))
            } else { rows.append(line) }
        }
        var out = page
        out.lines = rows
        return out
    }

    /// A shaded inset can be read one column at a time, with its label in either column.
    /// Use the painted background to bound the inset, never a guess about where its prose ends.
    private func arrangeBox(_ lines: inout [PDFLine], on page: PDFPageLayout) -> Range<Double>? {
        guard !page.paths.isEmpty,
              let label = lines.first(where: { $0.spans.contains { $0.size > body && $0.text.contains("BOX") }
                  && $0.text.has(#"\bBOX\s+\d+\.\d+\b"#) }),
              let range = label.text.firstRange(#"\bBOX\s+\d+\.\d+\b"#),
              let frame = page.paths.filter({ $0.filled && $0.width > page.width * 0.7 &&
                  $0.y <= label.y && $0.maxY > label.bottom && label.y - $0.y < 0.12 * page.height &&
                  $0.x <= label.x && $0.maxX >= label.x + label.width / 2
              }).min(by: { $0.height < $1.height }) else { return nil }

        let title = lines.filter { $0.y >= frame.y && abs($0.y - label.y) < 2 * body && ($0 == label || $0.size > 1.1 * body) }
            .sorted { ($0.y, $0.x) < ($1.y, $1.x) }
        let words = title.map { line in
            (line == label ? line.text.replacingCharacters(in: range, with: "") : line.text)
                .trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        let heading = ([String(label.text[range])] + words).joined(separator: " ")
        let rest = lines.filter { !title.contains($0) }
        var inset = rest.filter { $0.y >= frame.y && $0.y < frame.maxY }
        // Some PDFs put the right column first, followed by the left and then the source.
        // Leave full-width rows (including tables) in their original order.
        let middle = frame.x + frame.width / 2
        if !inset.contains(where: { $0.x < middle && $0.x + $0.width > middle }) {
            inset = inset.filter { $0.x < middle } + inset.filter { $0.x >= middle }
        }
        let line = PDFLine(heading, size: label.size, bold: true, x: label.x, y: label.y, width: label.width)
        lines = rest.filter { $0.y < frame.y } + [line] + inset + rest.filter { $0.y >= frame.maxY }
        return frame.y..<frame.maxY
    }

    /// The lines of a page in reading order, classified, with notes and decoration taken out.
    private func classify(_ page: PDFPageLayout, index: Int, repeated: Set<RunningHead>, notes: inout [(key: String, text: String)]) -> [PDFEntry] {
        // Upright text is left out, but not the caption of a sideways figure or table.
        var lines = page.lines.filter { !$0.vertical || PDFFigures.isCaption($0.text) }
        // A running head and a larger title can overlap. PDFKit then gives us a single
        // line with both fonts. Only remove the span that matches the running head.
        lines = lines.compactMap { line in
            guard inBand(line, page) else { return line }
            func repeatedHead(_ candidate: PDFLine) -> Bool {
                !repeated.isDisjoint(with: runningHeads(candidate, page: page, index: index))
            }
            if line.spans.count > 1, line.spans.contains(where: { $0.size > 1.15 * body }) {
                let kept = line.spans.filter { span in
                    span.size >= body || !repeatedHead(PDFLine(span.text, size: span.size, y: line.y))
                }
                return PDFLine(spans: kept, x: line.x, y: line.y, width: line.width, height: line.height)
            }
            guard line.size <= 1.15 * body else { return line }
            return line.text.has(Self.bareNumber) || repeatedHead(line) ? nil : line
        }
        let boxRange = arrangeBox(&lines, on: page)
        func inBox(_ line: PDFLine) -> Bool { boxRange?.contains(line.y) == true }
        // Tick labels of a chart, equation numbers: nothing to say. A number that ends a running sentence stays.
        var before: String?
        lines = lines.filter { line in
            let text = line.text.trimmingCharacters(in: .whitespaces)
            defer { before = text }
            guard !inBox(line), !text.contains(where: \.isLetter) else { return true }
            let continues = before.map { $0.contains(where: \.isLetter) && !(ended($0) || $0.hasSuffix(",") == false && $0.count < 4) } ?? false
            return continues || !(text.count <= 12 || text.split(separator: " ").count >= 5)
        }
        // Text inside a picture is part of the picture.
        let boxes = page.images.filter { Self.keeps($0, page) }
        lines = lines.filter { line in
            let cx = line.x + line.width / 2, cy = line.y + line.height / 2
            return !boxes.contains { cx >= $0.x && cx <= $0.x + $0.width && cy >= $0.y && cy <= $0.y + $0.height }
        }
        let all = lines.map { (line: $0, pieces: pieces(of: $0, page: index)) }
        var references = Set<String>()
        for entry in all { for case .note(_, let key) in entry.pieces { references.insert(key) } }

        // A footnote: small text low on the page that begins with its own number or symbol.
        var removed = Set<Int>()
        let candidates = all.indices.filter { !inBox(all[$0].line) && all[$0].line.size <= 0.88 * body && all[$0].line.y > 0.6 * page.height }.sorted { all[$0].line.y < all[$1].line.y }
        // The block starts at the first small line that begins with a number or symbol; small lines above it are something else.
        // A page of mostly small text is a page of notes, not a page with footnotes: it stays as it is.
        let blockStart = candidates.count * 100 <= all.count * 35 ? candidates.firstIndex { Self.footnoteLabel(all[$0].line) != nil } : nil
        if let blockStart, let label = Self.footnoteLabel(all[candidates[blockStart]].line)?.label,
           references.contains("\(index)-\(label)") || all[candidates[blockStart]].line.size <= 0.85 * body {
            var bodies: [(label: String, text: String)] = []
            for i in candidates[blockStart...] {
                if let start = Self.footnoteLabel(all[i].line) {
                    bodies.append((start.label, start.body))
                } else if !bodies.isEmpty {
                    let text = all[i].line.text.trimmingCharacters(in: .whitespaces)
                    bodies[bodies.count - 1].text += (bodies[bodies.count - 1].text.hasSuffix("-") || bodies[bodies.count - 1].text.hasSuffix("/") ? "" : " ") + text
                }
                removed.insert(i)
            }
            for b in bodies { notes.append(("\(index)-\(b.label)", b.text)) }
        }

        let remaining = all.indices.filter { !removed.contains($0) }
        let captioned = Self.pictureCaptions(remaining.map { all[$0].line }, images: boxes, page: page, body: body, leading: leading, full: full)
        let lefts = Self.columnLefts(remaining.map { all[$0].line }, body: body)
        var entries: [PDFEntry] = []
        var previous: PDFLine?
        for (position, i) in remaining.enumerated() {
            let (line, pieces) = all[i]
            let plain = pieces.reduce(into: "") { if case .text(let t) = $1 { $0 += t } }.trimmingCharacters(in: .whitespaces)
            let left = Self.left(of: line, in: lefts)
            let gap = previous.map { line.bottom - $0.bottom }
            var kind = PDFKind.body
            var entryPieces = pieces
            let caption = PDFFigures.isCaption(plain) && !refers(line, plain, after: entries.last)
            if let group = captioned[position] {
                var entry = PDFEntry(page: index, index: i, line: line, pieces: pieces, kind: .body, left: left)
                entry.captionOf = group
                entries.append(entry)
                previous = line
                continue
            }
            let boxTitle = inBox(line) && plain.has(#"^BOX\s+\d+\.\d+\b"#)
            if boxTitle || caption {
                kind = .body
            } else if let last = entries.last, case .heading = last.kind, last.page == index, line.bottom > last.line.bottom, line.bottom - last.line.bottom < 1.6 * last.line.size,
               abs(line.size - last.line.size) < 0.1 * last.line.size, abs(left - last.left) < 3 * body, plain.count < 60, !ended(plain), !plain.has(Self.bulletStart) {
                kind = last.kind
            } else if plain.has(Self.bulletStart) {
                kind = .bullet
                entryPieces = Self.strippingBullet(pieces)
            } else if let heading = headingClass(line, text: plain, gapAbove: gap, starts: previous == nil, following: remaining[(position + 1)...].prefix(4).map { all[$0].line }) {
                kind = heading
            }
            var entry = PDFEntry(page: index, index: i, line: line, pieces: entryPieces, kind: kind, left: left)
            entry.inBox = inBox(line)
            entry.boxTitle = boxTitle
            entry.isCaption = caption
            entries.append(entry)
            previous = line
        }
        // The words under pictures are read after the text of the page, each picture's words as a paragraph of their own.
        if entries.contains(where: { $0.captionOf != nil }) {
            entries = entries.filter { $0.captionOf == nil } + entries.filter { $0.captionOf != nil }.sorted { ($0.captionOf!, $0.line.y) < ($1.captionOf!, $1.line.y) }
        }
        // A footnote number that appears twice on a page (a subscript, say) belongs to the last of them.
        var seen: [String: Int] = [:]
        for entry in entries { for case .note(_, let key) in entry.pieces { seen[key, default: 0] += 1 } }
        var left = seen
        for e in entries.indices {
            entries[e].pieces = entries[e].pieces.map { piece in
                guard case .note(let label, let key) = piece, label.first?.isNumber == true, (seen[key] ?? 0) > 1 else { return piece }
                left[key, default: 0] -= 1
                return left[key] == 0 ? piece : .note(label: label, key: key + "-again\(left[key]!)")
            }
        }
        return entries
    }

    /// "Table 9.1." that goes straight on from a full line with an unfinished sentence is the end of that sentence, not a caption.
    private func refers(_ line: PDFLine, _ text: String, after previous: PDFEntry?) -> Bool {
        guard let p = previous, !p.isCaption, !p.isHeading, !ended(p.plain), p.line.width > 0.8 * full else { return false }
        let dy = line.bottom - p.line.bottom
        return dy > 0 && dy <= 1.3 * leading && abs(line.size - p.line.size) < 0.06 * p.line.size && (PDFFigures.isBareLabel(text) || line.width > 0.8 * full)
    }

    /// The number or symbol a footnote begins with, and the rest of its first line.
    private static func footnoteLabel(_ line: PDFLine) -> (label: String, body: String)? {
        let text = line.text.trimmingCharacters(in: .whitespaces)
        if line.spans.count > 1, let first = line.spans.first, first.size < 0.85 * line.spans.dropFirst().map(\.size).max()!,
           first.text.trimmingCharacters(in: .whitespaces).has(markerLabel) {
            let label = first.text.trimmingCharacters(in: .whitespaces)
            return (normalized(label: label), String(text.dropFirst(label.count)).trimmingCharacters(in: .whitespaces))
        }
        guard text.has(footnoteStart) else { return nil }
        let label = String(text.prefix { !$0.isWhitespace && ($0.isNumber || "*∗†‡§¶".contains($0)) })
        return (normalized(label: label), String(text.dropFirst(label.count)).trimmingCharacters(in: .whitespaces))
    }

    private static func strippingBullet(_ pieces: [PDFPiece]) -> [PDFPiece] {
        var pieces = pieces
        guard case .text(let first)? = pieces.first else { return pieces }
        pieces[0] = .text(first.sub(#"^\s*[•▪◦‣●·∙■]\s*"#, ""))
        return pieces
    }

    // MARK: columns

    /// The left edges of the text columns of a page: where most lines begin, grouped when they are close.
    private static func columnLefts(_ lines: [PDFLine], body: Double) -> [Double] {
        var weight: [Double: Int] = [:]
        for line in lines where abs(line.size - body) < 0.1 * body { weight[(line.x / 2).rounded() * 2, default: 0] += line.text.count }
        let xs = weight.keys.sorted()
        var groups: [[Double]] = []
        for x in xs {
            if let last = groups.last?.last, x - last <= 3 * body { groups[groups.count - 1].append(x) } else { groups.append([x]) }
        }
        return groups.compactMap { group in group.max { (weight[$0] ?? 0, -$0) < (weight[$1] ?? 0, -$1) } }
    }

    private static func left(of line: PDFLine, in lefts: [Double]) -> Double {
        guard !lefts.isEmpty else { return line.x }
        let before = lefts.filter { $0 <= line.x + 3 }
        return before.last ?? lefts[0]
    }

    // MARK: pictures

    /// Pictures that sit together (the portraits of a page, with their names in a cell of the grid) are placed before the first line
    /// that stands inside the group; the entry index for each picture, or nil where the usual rule applies.
    static func galleryAnchors(_ images: [PDFImage], entries: [PDFLine]) -> [Int?] {
        var result = [Int?](repeating: nil, count: images.count)
        guard images.count >= 2 else { return result }
        var group = Array(0..<images.count)
        func root(_ i: Int) -> Int { var i = i; while group[i] != i { i = group[i] }; return i }
        for a in images.indices {
            for b in images.indices where b > a {
                let p = images[a], q = images[b], gap = 14.0
                if q.x <= p.x + p.width + gap, p.x <= q.x + q.width + gap, q.y <= p.y + p.height + gap, p.y <= q.y + q.height + gap { group[root(b)] = root(a) }
            }
        }
        for r in Set(images.indices.map(root)) {
            let members = images.indices.filter { root($0) == r }
            guard members.count >= 2 else { continue }
            let x0 = members.map { images[$0].x }.min()!, x1 = members.map { images[$0].x + images[$0].width }.max()!
            let y0 = members.map { images[$0].y }.min()!, y1 = members.map { images[$0].y + images[$0].height }.max()!
            let first = entries.indices.first { i in
                let l = entries[i], cx = l.x + l.width / 2, cy = l.y + l.height / 2
                return cx >= x0 && cx <= x1 && cy >= y0 && cy <= y1
            }
            if let first { for m in members { result[m] = first } }
        }
        return result
    }

    /// Lines that are the words under a small picture (a portrait with its names): in the width of the picture, starting just below it
    /// and going on line after line. The picture's number for each line, or nil. Pictures as wide as a column keep the usual rule.
    static func pictureCaptions(_ lines: [PDFLine], images: [PDFImage], page: PDFPageLayout, body: Double, leading: Double, full: Double) -> [Int?] {
        var result = [Int?](repeating: nil, count: lines.count)
        // A picture with a "Figure N" label under it has a caption that is read in its place, like any other (a chart as wide as a column of a paper).
        let small = images.indices.filter { i in
            let image = images[i]
            // Small: narrow on the page, and narrower than a line of text. A chart as wide as a column of a two-column paper is not.
            guard image.width <= 0.45 * page.width, image.width <= 0.6 * full, !image.table else { return false }
            return !lines.contains { line in
                PDFFigures.isCaption(line.text) && line.x >= image.x - 14 && line.x <= image.x + image.width + 14
                    && line.y >= image.y + image.height - 4 && line.y - (image.y + image.height) < 2.5 * body
            }
        }
        guard !small.isEmpty else { return result }
        // A heading is never part of the words under a picture.
        let limit = 1.05 * body
        var tail: [Int: Double] = [:]   // picture -> bottom of the last caption line so far
        for (n, line) in lines.enumerated().sorted(by: { $0.element.y < $1.element.y }) {
            guard !text(of: line).isEmpty, !line.vertical, line.size < limit else { continue }
            let under = small.filter { i in
                let image = images[i]
                return line.x >= image.x - 14 && line.x + line.width <= image.x + image.width + 14 && line.y >= image.y + image.height - 4
                    && (tail[i] != nil ? line.y - tail[i]! < 5 * body : line.y - (image.y + image.height) < 2.5 * body)
            }
            // The nearest picture above.
            guard let i = under.max(by: { images[$0].y + images[$0].height < images[$1].y + images[$1].height }) else { continue }
            // A picture below it in the same column ends the words of this one.
            guard !small.contains(where: { j in j != i && images[j].y < line.y + line.height && images[j].y + images[j].height > line.y && images[j].x < images[i].x + images[i].width && images[j].x + images[j].width > images[i].x }) else { continue }
            result[n] = i
            tail[i] = line.bottom
        }
        return result
    }

    private static func text(of line: PDFLine) -> String { line.text.trimmingCharacters(in: .whitespaces) }

    /// Gives each picture the caption nearest to it, above or below (left or right of it for sideways text): the entry that begins it.
    /// The lines of the same size between a caption and the picture under it are the rest of the caption.
    private func captions(of images: [PDFImage], in entries: inout [PDFEntry]) -> [Int: (entry: Int, above: Bool)] {
        var pairs: [(gap: Double, image: Int, entry: Int, above: Bool)] = []
        for (e, entry) in entries.enumerated() where entry.isCaption && entry.captionOf == nil {
            let c = entry.line
            for (k, image) in images.enumerated() {
                let across = c.vertical ? min(c.bottom, image.y + image.height) - max(c.y, image.y) : min(c.x + c.width, image.x + image.width) - max(c.x, image.x)
                guard across > 0 else { continue }
                let before = c.vertical ? image.x - (c.x + c.width) : image.y - c.bottom
                let after = c.vertical ? c.x - (image.x + image.width) : c.y - (image.y + image.height)
                if before >= -3, before <= 4 * body { pairs.append((before, k, e, true)) }
                if after >= -3, after <= 4 * body { pairs.append((after, k, e, false)) }
            }
        }
        var out: [Int: (entry: Int, above: Bool)] = [:]
        var taken = Set<Int>()
        for pair in pairs.sorted(by: { ($0.gap, $0.image) < ($1.gap, $1.image) }) where out[pair.image] == nil && !taken.contains(pair.entry) {
            out[pair.image] = (pair.entry, pair.above)
            taken.insert(pair.entry)
            guard pair.above else { continue }
            let first = entries[pair.entry].line
            var e = pair.entry + 1
            while e < entries.count, !entries[e].isCaption, abs(entries[e].line.size - first.size) < 0.06 * first.size,
                  entries[e].line.y > first.y, entries[e].line.bottom <= images[pair.image].y + 2 {
                entries[e].tail = true
                entries[e].kind = .body
                e += 1
            }
        }
        return out
    }

    static func keeps(_ image: PDFImage, _ page: PDFPageLayout) -> Bool {
        if image.table { return image.width >= 50 && image.height >= 24 && image.width * image.height <= 0.9 * page.width * page.height }
        return image.width >= 50 && image.height >= 50 && image.width * image.height <= 0.7 * page.width * page.height
    }

    // MARK: paragraphs

    private func ended(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        return ".!?:\"”’)".contains(last) && !(last == ")" && !text.dropLast().hasSuffix("."))
    }

    private func indented(_ e: PDFEntry) -> Bool {
        let d = e.line.x - e.left
        return d > 0.6 * body && d < 4.5 * body
    }

    /// Whether the line `e` goes on the caption that `p` is part of: the same size and indent (or centred under it), close below, and the caption has not ended.
    private func captionContinues(_ p: PDFEntry, _ e: PDFEntry) -> Bool {
        if e.tail { return true }
        guard !e.isHeading, !p.isHeading, e.kind != .bullet, e.captionOf == nil, p.captionOf == nil, !e.isCaption, p.page == e.page else { return false }
        // The next line of a caption starts where the first does, or is centred under it.
        let centred = abs((e.line.x + e.line.width / 2) - (p.line.x + p.line.width / 2)) < body
        guard abs(e.line.size - p.line.size) < 0.06 * p.line.size, centred || abs(p.left - e.left) < 3 * body && abs(e.line.x - p.line.x) < 2 * body else { return false }
        guard e.line.bottom > p.line.bottom, e.line.bottom - p.line.bottom <= 1.6 * leading else { return false }
        if ended(p.plain), p.line.width < 0.78 * full || abs(p.line.size - body) < 0.06 * body { return false }
        return true
    }

    /// Move an inset or caption interrupting a sentence behind its paragraph, even across pages.
    private func settingFloats(_ entries: [PDFEntry]) -> [PDFEntry] {
        var list = entries
        var i = 1
        while i < list.count {
            let box = list[i].boxTitle
            guard box || list[i].isCaption, !list[i].isHeading, list[i].captionOf == nil else { i += 1; continue }
            var j = i
            if box {
                while j + 1 < list.count, list[j + 1].inBox, list[j + 1].page == list[i].page { j += 1 }
            } else {
                while j + 1 < list.count, list[j + 1].isCaption || captionContinues(list[j], list[j + 1]) { j += 1 }
            }
            guard j + 1 < list.count else { break }
            let before = list[i - 1], after = list[j + 1]
            guard !before.inBox, !after.inBox, before.kind == .body, before.captionOf == nil, !before.isCaption,
                  !ended(before.plain) || (box && before.plain.hasSuffix("”")),
                  after.kind == .body, after.captionOf == nil, after.plain.first?.isLowercase == true else { i = j + 1; continue }
            // The end of the paragraph the sentence is in.
            var end = j + 1
            list[end].resumes = true
            while end + 1 < list.count, !list[end + 1].isCaption, relation(list[end], list[end + 1], inCaption: false) != .paragraph { end += 1 }
            let group = Array(list[i...j])
            list.removeSubrange(i...j)
            list.insert(contentsOf: group, at: end - group.count + 1)
            i = end + 1
        }
        return list
    }

    private func relation(_ p: PDFEntry, _ e: PDFEntry, inCaption: Bool) -> PDFRelation {
        if p.boxTitle || e.boxTitle || p.inBox != e.inBox { return .paragraph }
        if inCaption, !captionContinues(p, e) { return .paragraph }
        if p.isHeading || e.isHeading {
            if case .heading(let a, let ab) = p.kind, case .heading(let b, let bb) = e.kind, a == b, ab == bb, p.page == e.page,
               e.line.bottom > p.line.bottom, e.line.bottom - p.line.bottom < 1.6 * p.line.size { return .space }
            return .paragraph
        }
        if e.kind == .bullet || e.isCaption { return .paragraph }
        if e.tail, !p.plain.hasSuffix("-") { return .space }
        if p.captionOf != e.captionOf { return .paragraph }
        let samePage = p.page == e.page
        let sameColumn = abs(p.left - e.left) < 3 * body
        if samePage, sameColumn, !e.resumes, e.line.bottom > p.line.bottom, e.line.bottom - p.line.bottom > 1.6 * leading { return .paragraph }
        let text = p.plain
        if ended(text), p.line.width < 0.78 * full || p.isCaption { return .paragraph }
        // The row of a table: short, and mostly numbers.
        if p.captionOf == nil, p.line.width < 0.85 * full, text.filter(\.isNumber).count * 100 >= text.count * 30 { return .paragraph }
        if !e.resumes, indented(e), !indented(p), p.kind != .bullet, abs(p.line.x - p.left) < 1.5 + 0.2 * body { return .paragraph }
        // The 9/11 report sets its line-end hyphens as "=": a letter, "=", and a line that goes on in lower case.
        if text.hasSuffix("="), text.dropLast().last?.isLetter == true, e.plain.first?.isLowercase == true { return .glue(dropHyphen: true) }
        if text.hasSuffix("-") || text.hasSuffix("\u{AD}") || text.hasSuffix("\u{2010}") {
            let stem = text.dropLast()
            guard stem.last?.isLetter == true || stem.last?.isNumber == true else { return .space }
            guard let first = e.plain.first else { return .space }
            if text.hasSuffix("\u{AD}") { return .glue(dropHyphen: true) }
            if first.isLowercase, !(e.plain.split(separator: " ").first?.dropLast().contains("-") ?? false) {
                let head = stem.split(separator: " ").last.map(String.init) ?? "", tail = e.plain.prefix { $0.isLetter }
                let joined = (head + "-" + tail).lowercased().trimmingCharacters(in: .punctuationCharacters)
                return .glue(dropHyphen: !compounds.contains(joined))
            }
            return .glue(dropHyphen: false)
        }
        return .space
    }

    mutating func run() -> (text: String, structure: Structure, starts: [Int]) {
        let repeated = repeatedKeys()
        var perPage: [[PDFEntry]] = []
        var notes: [(key: String, text: String)] = []
        // Pictures with a caption stand beside it, wherever it is read: entry -> assets before and after the caption.
        var ahead: [Int: [String]] = [:], under: [Int: [String]] = [:]
        var trailing: [Int: [String]] = [:]
        func id(_ e: PDFEntry) -> Int { e.page * 100_000 + e.index }
        for (i, page) in pages.enumerated() {
            var entries = classify(page, index: i, repeated: repeated, notes: &notes)
            let kept = page.images.filter { Self.keeps($0, page) }
            let matches = captions(of: kept, in: &entries)
            for (k, pair) in matches {
                let anchor = id(entries[pair.entry])
                if pair.above { under[anchor] = [kept[k].asset] } else { ahead[anchor] = [kept[k].asset] }
            }
            // Pictures without a caption wait for the paragraph beside them.
            let loose = kept.indices.filter { matches[$0] == nil }.map { kept[$0] }.sorted { ($0.y, $0.x) < ($1.y, $1.x) }
            let grouped = Self.galleryAnchors(loose, entries: entries.map(\.line))
            for (k, image) in loose.enumerated() {
                let wide = image.width > 0.6 * page.width
                let position = grouped[k] ?? entries.firstIndex { e in
                    e.line.y >= image.y - 2 && (wide || (e.line.x + e.line.width > image.x && e.line.x < image.x + image.width))
                }
                if let position { ahead[id(entries[position]), default: []].append(image.asset) } else { trailing[i, default: []].append(image.asset) }
            }
            perPage.append(entries)
        }
        // Heading levels: the larger the size, the higher; sizes within half a point are one level.
        let headingSizes = Set(perPage.joined().compactMap { e -> Int? in if case .heading(let size, _) = e.kind { Self.levelCode(size) } else { nil } }).sorted(by: >)
        var levels: [Int: Int] = [:]
        for (rank, size) in headingSizes.enumerated() { levels[size] = min(rank + 1, 4) }

        var builder = StructureBuilder()
        var starts: [Int?] = Array(repeating: nil, count: pages.count)
        // Pictures to add once the caption above them is read, and those that wait to be told where their caption starts.
        var after: [String] = [], captioned: [Int] = []
        let flat = settingFloats(perPage.flatMap { $0 })
        func close() {
            let count = builder.captionCount
            builder.flush()
            guard builder.captionCount > count, let start = builder.captionStart else { return }
            for f in captioned { builder.setCaption(of: f, to: start) }
            captioned = []
            for asset in after { builder.setCaption(of: builder.addFigure(asset: asset, alt: nil), to: start) }
            after = []
        }
        var noteBodies: [String: String] = [:]
        for n in notes where noteBodies[n.key] == nil { noteBodies[n.key] = n.text }
        for (key, text) in noteBodies { builder.setNote(body: text, for: key) }

        var currentPage = 0
        var before: PDFRelation = .paragraph
        var captionOpen = false
        for (i, e) in flat.enumerated() {
            // A page with only pictures hands them to the next paragraph.
            while currentPage < e.page {
                for asset in trailing[currentPage] ?? [] { _ = builder.addFigure(asset: asset, alt: nil) }
                currentPage += 1
            }
            let inCaption = before == .paragraph ? e.isCaption && e.captionOf == nil && !e.isHeading : captionOpen
            let relationToNext: PDFRelation? = i + 1 < flat.count ? relation(e, flat[i + 1], inCaption: inCaption) : nil
            captionOpen = inCaption && relationToNext != .paragraph && relationToNext != nil

            let startsParagraph = before == .paragraph
            if startsParagraph { close() }
            for asset in ahead[id(e)] ?? [] {
                let f = builder.addFigure(asset: asset, alt: nil)
                if e.isCaption { captioned.append(f) }
            }
            after += under[id(e)] ?? []
            if startsParagraph {
                var context = StructureBuilder.Context()
                switch e.kind {
                case .heading(let size, _):
                    context.kind = .heading
                    context.level = levels[Self.levelCode(size)] ?? 1
                case .bullet:
                    context.kind = .listItem
                    context.level = 1
                    builder.freshItem = true
                    builder.itemNumber = nil
                case .body:
                    if e.isCaption || e.captionOf != nil { context.kind = .caption }
                }
                builder.context = context
            }
            if starts[e.page] == nil {
                let glue = !startsParagraph && { if case .glue = before { true } else { false } }()
                starts[e.page] = builder.isOpen ? builder.caret + (glue ? 0 : 1) : builder.nextStart
            }
            if before == .space { builder.add(" ") }
            var drop = false
            if case .glue(let d)? = relationToNext { drop = d }
            emit(e, dropHyphen: drop, into: &builder)
            before = relationToNext ?? .paragraph
            if case .heading = e.kind, relationToNext == .paragraph { builder.flush() }
        }
        close()
        for p in currentPage..<pages.count { for asset in trailing[p] ?? [] { _ = builder.addFigure(asset: asset, alt: nil) } }
        let (text, structure) = builder.finish()
        var resolved = starts
        var next = text.utf16.count
        // A whole page of boxed text can move past the first sentence on the following page.
        for i in resolved.indices.reversed() {
            if let s = resolved[i] { next = min(next, s) }
            resolved[i] = next
        }
        return (text, structure, resolved.map { min($0 ?? 0, text.utf16.count) })
    }

    /// Size in quarter points to half points.
    private static func levelCode(_ size: Int) -> Int { (size + 1) / 2 }

    private func emit(_ e: PDFEntry, dropHyphen: Bool, into builder: inout StructureBuilder) {
        var pieces = e.pieces
        if dropHyphen, let at = pieces.lastIndex(where: { if case .text = $0 { true } else { false } }), case .text(let t) = pieces[at] {
            var s = t.trimmingCharacters(in: .whitespaces)
            if s.hasSuffix("-") || s.hasSuffix("=") || s.hasSuffix("\u{AD}") || s.hasSuffix("\u{2010}") { s.removeLast() }
            pieces[at] = .text(s)
        }
        var afterNote = false
        for piece in pieces {
            switch piece {
            case .text(var t):
                t = PDFText.splitGluedWords(PDFText.repairSpacing(t))
                if afterNote {
                    afterNote = false
                    let stripped = t.drop { $0.isWhitespace }
                    if let c = stripped.first, ".,;:!?)”’".contains(c) { t = String(stripped) } else if !t.isEmpty, !t.first!.isWhitespace { t = " " + t }
                }
                builder.add(t)
            case .note(let label, let key):
                builder.addNoteReference(label: label, key: key)
                afterNote = true
            }
        }
    }
}

/// Compiled patterns are kept: a PDF has tens of thousands of lines.
final class RegexCache: @unchecked Sendable {
    static let shared = RegexCache()
    private var items: [String: NSRegularExpression] = [:]
    private let lock = NSLock()

    func has(_ pattern: String, in text: String, ci: Bool = false) -> Bool {
        get(pattern, ci: ci).firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }

    func get(_ pattern: String, ci: Bool) -> NSRegularExpression {
        lock.lock()
        defer { lock.unlock() }
        let key = (ci ? "i" : "s") + pattern
        if let found = items[key] { return found }
        let made = try! NSRegularExpression(pattern: pattern, options: ci ? [.caseInsensitive] : [])
        items[key] = made
        return made
    }
}

private extension String {
    func has(_ pattern: String, ci: Bool = false) -> Bool {
        RegexCache.shared.has(pattern, in: self, ci: ci)
    }

    func sub(_ pattern: String, _ template: String) -> String {
        RegexCache.shared.get(pattern, ci: false).stringByReplacingMatches(in: self, range: NSRange(location: 0, length: utf16.count), withTemplate: template)
    }
}

private extension String {
    /// The first match of a pattern.
    func firstRange(_ pattern: String) -> Range<Index>? {
        guard let match = RegexCache.shared.get(pattern, ci: false).firstMatch(in: self, range: NSRange(location: 0, length: utf16.count)) else { return nil }
        return Range(match.range, in: self)
    }
}
