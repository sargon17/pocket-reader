import Foundation

/// Versions of the parsers that produce a `Structure`. A book stores the version that made it (`Details.version`);
/// when a newer version exists and the book's source file is kept, the book is read again on open.
/// Raise a number when its parser changes what it produces. PDF is 6: headings, notes, figures and clean text from fonts and places; captions under pictures; words a file ran together; captions only where one is, sentences kept whole across a figure; framed and sideways figures and tables as one picture with its caption.
public enum ParserVersion {
    public static let epub = 1
    public static let markdown = 1
    public static let pdf = 7
}

/// What the page view needs beyond the spoken string: headings, lists, quotes, emphasis, figures and notes.
///
/// The spoken string (`Book`) keeps its exact shape: paragraphs split by one `\n`, words by single spaces, no empty
/// paragraph, `Book.clean(text) == text`. Nothing that is not spoken is in it: no list marker, no footnote number,
/// no object character, no alt text. This sidecar lives beside it and points into it with UTF-16 offsets, so every
/// consumer of offsets (speech, highlight, pages, chapters, saved position, stats) is untouched by it.
///
/// The sidecar is sparse and optional. A paragraph with no block is a plain body paragraph. A book with no
/// sidecar is shown flat, as before. `validated(for:)` drops every entry that does not line up with the text.
public struct Structure: Codable, Equatable, Sendable {
    /// Paragraphs that are not plain body text, sorted by `at`. At most one per paragraph.
    public var blocks: [Block] = []
    /// Emphasis inside paragraphs, sorted by `at`, never overlapping, never crossing a paragraph end.
    public var runs: [Run] = []
    /// Images, sorted by `at`; figures with the same `at` keep their order.
    public var figures: [Figure] = []
    /// Footnotes and endnotes, sorted by `at`; their text is not in the spoken string.
    public var notes: [Note] = []
    /// Where reading should begin (a paragraph start): the first page of the body of an EPUB, after the front
    /// matter (Gutenberg licence, imprint). The front matter stays in the text above it. Nil: begin at 0.
    public var start: Int?

    public init(blocks: [Block] = [], runs: [Run] = [], figures: [Figure] = [], notes: [Note] = [], start: Int? = nil) {
        self.blocks = blocks
        self.runs = runs
        self.figures = figures
        self.notes = notes
        self.start = start
    }

    public var isEmpty: Bool { blocks.isEmpty && runs.isEmpty && figures.isEmpty && notes.isEmpty && start == nil }

    private enum Keys: String, CodingKey { case blocks, runs, figures, notes, start }

    // Every key is optional on decode, so a sidecar from another version never blanks a book.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        if let old = try? c.decodeIfPresent([LegacyBlock].self, forKey: .blocks), !old.isEmpty {
            // Saved by the web-article build, where a block carries its own runs and a kind with a payload.
            blocks = old.compactMap(\.block)
            runs = old.flatMap(\.runs)
        } else {
            blocks = (try? c.decodeIfPresent([Block].self, forKey: .blocks)) ?? []
            runs = (try? c.decodeIfPresent([Run].self, forKey: .runs)) ?? []
        }
        figures = (try? c.decodeIfPresent([Figure].self, forKey: .figures)) ?? []
        // A caption block at a figure's place is that figure's caption (the web-article build did not record the tie).
        let captions = Set(blocks.filter { $0.kind == .caption }.map(\.at))
        for index in figures.indices where figures[index].caption == nil && captions.contains(figures[index].at) {
            figures[index].caption = figures[index].at
        }
        notes = (try? c.decodeIfPresent([Note].self, forKey: .notes)) ?? []
        start = try? c.decodeIfPresent(Int.self, forKey: .start)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        if !blocks.isEmpty { try c.encode(blocks, forKey: .blocks) }
        if !runs.isEmpty { try c.encode(runs, forKey: .runs) }
        if !figures.isEmpty { try c.encode(figures, forKey: .figures) }
        if !notes.isEmpty { try c.encode(notes, forKey: .notes) }
        try c.encodeIfPresent(start, forKey: .start)
    }

    /// The entries that line up with `book`: blocks and figures at paragraph starts (a figure may also sit at the end
    /// of the text), runs inside one paragraph, notes inside the text. The rest is dropped; nothing is moved.
    public func validated(for book: Book) -> Structure {
        let starts = Set(book.paragraphs.map(\.start))
        var out = Structure()
        var seen = Set<Int>()
        for var block in blocks.sorted(by: { $0.at < $1.at }) where starts.contains(block.at) && !seen.contains(block.at) {
            if block.kind == .heading { block.level = min(max(block.level, 1), 6) }
            if block.kind == .listItem { block.level = max(block.level, 1) }
            block.quote = max(block.quote, 0)
            seen.insert(block.at)
            out.blocks.append(block)
        }
        var runEnd = -1
        for run in runs.sorted(by: { $0.at < $1.at }) where run.length > 0 && !run.style.isEmpty && run.at >= runEnd && run.at >= 0 && run.end <= book.length {
            guard book.paragraphs[book.paragraph(at: run.at)].end >= run.end else { continue }
            out.runs.append(run)
            runEnd = run.end
        }
        let sortedFigures = figures.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
        for var figure in sortedFigures where !figure.asset.isEmpty && (starts.contains(figure.at) || figure.at == book.length) {
            if let caption = figure.caption, !starts.contains(caption) { figure.caption = nil }
            out.figures.append(figure)
        }
        for note in notes.enumerated().sorted(by: { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }).map(\.element)
            where note.at >= 0 && note.at <= book.length && !note.text.isEmpty {
            out.notes.append(note)
        }
        out.start = start.flatMap { starts.contains($0) ? $0 : nil }
        return out
    }
}

/// How a paragraph is set. Orthogonal parts combine: a list item in a quote has `kind == .listItem` and `quote == 1`.
public struct Block: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Body text; stored only when it is in a quote or continues a split paragraph.
        case paragraph
        /// `level` 1 to 6.
        case heading
        /// `level` is the depth, from 1. `number` is the ordinal shown for a numbered list, nil for a bullet.
        /// The marker is not in the text: the view draws it, before the first line only (not when `continued`).
        case listItem
        /// Preformatted text, one paragraph per line.
        case code
        /// The caption of a figure or table; it is spoken.
        case caption
    }

    /// UTF-16 offset of the paragraph start.
    public var at: Int
    public var kind: Kind
    public var level: Int
    public var number: Int?
    /// Depth of block quotes around the paragraph, 0 for none.
    public var quote: Int
    /// True when this paragraph is the rest of one that was cut at the 1500-unit limit, or a second paragraph
    /// inside a list item: set it without a gap above and, for a list item, without a marker.
    public var continued: Bool

    public init(at: Int, kind: Kind = .paragraph, level: Int = 0, number: Int? = nil, quote: Int = 0, continued: Bool = false) {
        self.at = at
        self.kind = kind
        self.level = level
        self.number = number
        self.quote = quote
        self.continued = continued
    }

    private enum Keys: String, CodingKey { case at, kind, level, number, quote, continued }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        at = try c.decode(Int.self, forKey: .at)
        kind = (try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? .paragraph
        level = (try? c.decodeIfPresent(Int.self, forKey: .level)) ?? 0
        number = try? c.decodeIfPresent(Int.self, forKey: .number)
        quote = (try? c.decodeIfPresent(Int.self, forKey: .quote)) ?? 0
        continued = (try? c.decodeIfPresent(Bool.self, forKey: .continued)) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(at, forKey: .at)
        if kind != .paragraph { try c.encode(kind, forKey: .kind) }
        if level != 0 { try c.encode(level, forKey: .level) }
        try c.encodeIfPresent(number, forKey: .number)
        if quote != 0 { try c.encode(quote, forKey: .quote) }
        if continued { try c.encode(true, forKey: .continued) }
    }
}

/// A block as the web-article build saved it: `{"at":0,"kind":{"heading":{"_0":2}},"runs":[{"at":0,"length":3,"bold":true,"italic":false}]}`.
/// Its kind is an enum with a payload (`quote`, `caption`, `paragraph` have none; `list` carries its marker, "•" or "3.").
private struct LegacyBlock: Decodable {
    var at: Int
    var kind: Kind
    var runs: [Run]

    enum Kind: Decodable {
        case heading(Int), quote, list(String), caption, paragraph

        private enum Keys: String, CodingKey { case heading, quote, list, caption, paragraph }
        private enum Payload: String, CodingKey { case _0 }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            if c.contains(.heading) {
                self = .heading(try c.nestedContainer(keyedBy: Payload.self, forKey: .heading).decode(Int.self, forKey: ._0))
            } else if c.contains(.list) {
                self = .list(try c.nestedContainer(keyedBy: Payload.self, forKey: .list).decode(String.self, forKey: ._0))
            } else if c.contains(.quote) { self = .quote
            } else if c.contains(.caption) { self = .caption
            } else if c.contains(.paragraph) { self = .paragraph
            } else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown kind")) }
        }
    }

    private struct OldRun: Decodable { var at: Int, length: Int, bold: Bool, italic: Bool }
    private enum Keys: String, CodingKey { case at, kind, runs }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        at = try c.decode(Int.self, forKey: .at)
        kind = try c.decode(Kind.self, forKey: .kind)
        runs = ((try? c.decodeIfPresent([OldRun].self, forKey: .runs)) ?? []).compactMap { old in
            var style: Run.Style = []
            if old.italic { style.insert(.italic) }
            if old.bold { style.insert(.bold) }
            return style.isEmpty ? nil : Run(at: old.at, length: old.length, style: style)
        }
    }

    /// The block in the current model, nil for a plain paragraph.
    var block: Block? {
        switch kind {
        case .heading(let level): Block(at: at, kind: .heading, level: level)
        case .quote: Block(at: at, quote: 1)
        case .list(let marker): Block(at: at, kind: .listItem, level: 1, number: Int(marker.filter(\.isNumber)))
        case .caption: Block(at: at, kind: .caption)
        case .paragraph: nil
        }
    }
}

/// A stretch of text in one paragraph with a style. Offsets are absolute UTF-16 offsets in the whole text.
public struct Run: Codable, Equatable, Sendable {
    public struct Style: OptionSet, Codable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let italic = Style(rawValue: 1)
        public static let bold = Style(rawValue: 2)
        public static let code = Style(rawValue: 4)
        /// Real text raised (an exponent, "4th"); not a note marker, which is a `Note`.
        public static let superscript = Style(rawValue: 8)
        public static let `subscript` = Style(rawValue: 16)
    }

    public var at: Int
    public var length: Int
    public var style: Style
    public var end: Int { at + length }

    public init(at: Int, length: Int, style: Style) {
        self.at = at
        self.length = length
        self.style = style
    }
}

/// An image. It is not in the spoken string: it is a zero-length anchor.
public struct Figure: Codable, Equatable, Sendable {
    /// Where it sits: the start of the paragraph that follows it, so the view shows it above that paragraph;
    /// the length of the text for an image after the last paragraph. A jump to `at` shows it above the word.
    public var at: Int
    /// File name inside the book's assets folder. The importer may change the extension when it re-encodes.
    public var asset: String
    /// Description for VoiceOver. Never spoken by the voice.
    public var alt: String?
    /// Pixel size of the stored file, so the view reserves its height without decoding. Set by the app.
    public var width: Int?
    public var height: Int?
    /// Start of the caption paragraph (a block of kind `.caption`), spoken like any text. Usually equal to `at`.
    public var caption: Int?
    /// Web articles: the address the picture came from and its place among the page's blocks, so a picture that
    /// failed to download can be matched and fetched again.
    public var identity: String?
    public var sourceIndex: Int?
    /// PDF: where on its page the picture is. The app cuts it out of the kept source file when it is first shown.
    public var region: PageBox?

    public init(at: Int, asset: String, alt: String? = nil, width: Int? = nil, height: Int? = nil, caption: Int? = nil,
                identity: String? = nil, sourceIndex: Int? = nil) {
        self.at = at
        self.asset = asset
        self.alt = alt
        self.width = width
        self.height = height
        self.caption = caption
        self.identity = identity
        self.sourceIndex = sourceIndex
    }

    private enum Keys: String, CodingKey { case at, asset, name, alt, width, height, caption, identity, sourceIndex, region }

    // The web-article build named the file `name`; both spellings decode.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        at = try c.decode(Int.self, forKey: .at)
        asset = try c.decodeIfPresent(String.self, forKey: .asset) ?? c.decode(String.self, forKey: .name)
        alt = try? c.decodeIfPresent(String.self, forKey: .alt)
        width = try? c.decodeIfPresent(Int.self, forKey: .width)
        height = try? c.decodeIfPresent(Int.self, forKey: .height)
        caption = try? c.decodeIfPresent(Int.self, forKey: .caption)
        identity = try? c.decodeIfPresent(String.self, forKey: .identity)
        sourceIndex = try? c.decodeIfPresent(Int.self, forKey: .sourceIndex)
        region = try? c.decodeIfPresent(PageBox.self, forKey: .region)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(at, forKey: .at)
        try c.encode(asset, forKey: .asset)
        try c.encodeIfPresent(alt, forKey: .alt)
        try c.encodeIfPresent(width, forKey: .width)
        try c.encodeIfPresent(height, forKey: .height)
        try c.encodeIfPresent(caption, forKey: .caption)
        try c.encodeIfPresent(identity, forKey: .identity)
        try c.encodeIfPresent(sourceIndex, forKey: .sourceIndex)
        try c.encodeIfPresent(region, forKey: .region)
    }
}

/// A box on a page of a PDF, in the page's units, measured from the top left corner of its crop box. `page` counts from 0.
public struct PageBox: Codable, Equatable, Sendable {
    public var page: Int
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(page: Int, x: Double, y: Double, width: Double, height: Double) {
        self.page = page
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// Pixels for each unit of the page: up to 3, with no side longer than `longEdge`.
    public func scale(longEdge: Int) -> Double { min(3, Double(longEdge) / max(width, height, 1)) }

    /// The size of the picture cut out at that scale.
    public func pixels(longEdge: Int) -> (width: Int, height: Int) {
        let scale = scale(longEdge: longEdge)
        func side(_ length: Double) -> Int { min(max(Int((length * scale).rounded(.up)), 1), longEdge) }
        return (side(width), side(height))
    }
}

extension Structure {
    /// Gives every figure of a PDF its place on its page and its size in pixels. A figure without a box is dropped.
    public mutating func placeFigures(in layouts: [PDFPageLayout], longEdge: Int) {
        var regions: [String: PageBox] = [:]
        for (page, layout) in layouts.enumerated() {
            for image in layout.images { regions[image.asset] = PageBox(page: page, x: image.x, y: image.y, width: image.width, height: image.height) }
        }
        figures = figures.compactMap { figure in
            guard let region = regions[figure.asset], region.width > 0, region.height > 0 else { return nil }
            var figure = figure
            figure.region = region
            (figure.width, figure.height) = region.pixels(longEdge: longEdge)
            return figure
        }
    }
}

/// A footnote or endnote. Marker and body are silent; the view shows a small raised marker and the text in a sheet.
public struct Note: Codable, Equatable, Sendable {
    /// The end of the word the marker follows (UTF-16): the marker is drawn after the character before `at`.
    public var at: Int
    /// The marker as the book shows it ("1", "*", "[3]").
    public var label: String
    /// The body; paragraphs separated by `\n`. Not in the spoken string.
    public var text: String

    public init(at: Int, label: String, text: String) {
        self.at = at
        self.label = label
        self.text = text
    }
}

/// Lookups of a validated `Structure` by place, for a view that builds rows from paragraphs.
public struct StructureIndex: Sendable {
    public let structure: Structure
    private let blocksByStart: [Int: Block]

    public init(_ structure: Structure) {
        self.structure = structure
        blocksByStart = Dictionary(structure.blocks.map { ($0.at, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The block of the paragraph that starts at `start`, or nil for plain body text.
    public func block(at start: Int) -> Block? { blocksByStart[start] }

    /// The runs inside `start..<end`, in order.
    public func runs(from start: Int, to end: Int) -> ArraySlice<Run> { slice(structure.runs, from: start, to: end) { $0.at } }

    /// The figures to show above the paragraph that starts at `start`, in order. Pass the text length for those after the last paragraph.
    public func figures(at start: Int) -> ArraySlice<Figure> { slice(structure.figures, from: start, to: start + 1) { $0.at } }

    /// The note markers with `at` in `start...end` (a marker sits at the end of a word, so the end counts).
    public func notes(from start: Int, to end: Int) -> ArraySlice<Note> { slice(structure.notes, from: start, to: end + 1) { $0.at } }

    private func slice<T>(_ items: [T], from: Int, to: Int, key: (T) -> Int) -> ArraySlice<T> {
        var low = 0, high = items.count
        while low < high { let mid = (low + high) / 2; if key(items[mid]) < from { low = mid + 1 } else { high = mid } }
        var end = low
        while end < items.count, key(items[end]) < to { end += 1 }
        return items[low..<end]
    }
}

/// What belongs to a text and does not change while reading. Kept apart from the list, which is saved often.
/// Every field except the first two is optional: a file written by an older build still decodes.
public struct Details: Codable, Sendable, Equatable {
    public var chapters: [Chapter] = []
    /// Where the pages of a PDF start.
    public var pages: [Int] = []
    /// The `ParserVersion` that read the file; nil for a book imported before versions existed.
    public var version: Int?
    public var structure: Structure?
    /// Web articles: the page the text was read from.
    public var source: URL?
    /// Web articles: how many pictures could not be downloaded or are gone.
    public var missingImages: Int?
    /// The parser version whose reading of the kept file failed or was refused, so the book is not read again with it on every open.
    public var triedVersion: Int?

    public init(chapters: [Chapter] = [], pages: [Int] = [], version: Int? = nil, structure: Structure? = nil,
                source: URL? = nil, missingImages: Int? = nil, triedVersion: Int? = nil) {
        self.chapters = chapters
        self.pages = pages
        self.version = version
        self.structure = structure
        self.source = source
        self.missingImages = missingImages
        self.triedVersion = triedVersion
    }

    private enum CodingKeys: String, CodingKey { case chapters, pages, version, structure, source, missingImages, triedVersion }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        chapters = (try? c.decodeIfPresent([Chapter].self, forKey: .chapters)) ?? []
        pages = (try? c.decodeIfPresent([Int].self, forKey: .pages)) ?? []
        version = try? c.decodeIfPresent(Int.self, forKey: .version)
        structure = try? c.decodeIfPresent(Structure.self, forKey: .structure)
        source = try? c.decodeIfPresent(URL.self, forKey: .source)
        missingImages = try? c.decodeIfPresent(Int.self, forKey: .missingImages)
        triedVersion = try? c.decodeIfPresent(Int.self, forKey: .triedVersion)
    }
}
