import Foundation

/// Builds the spoken string and its `Structure` in one pass, so every offset is computed on the final text.
/// Whitespace is collapsed and long paragraphs are cut here exactly as `Book.clean` does, so `Book.clean(text) == text`.
///
/// Used by the HTML and Markdown readers. Call `add` for text, `flush` at a block boundary, and set `context`
/// for the paragraph that comes next.
struct StructureBuilder {
    /// How the paragraph that starts next is set.
    struct Context: Equatable {
        var kind: Block.Kind = .paragraph
        var level = 0
        var quote = 0
    }

    private(set) var text = ""
    /// UTF-16 length of `text`.
    private(set) var length = 0
    private(set) var blocks: [Block] = []
    private(set) var runs: [Run] = []
    private(set) var figures: [Figure] = []
    private var pending: [(at: Int, label: String, key: String)] = []
    private var bodies: [String: String] = [:]
    private var waiting: [Int] = []

    /// Set before the first character of a paragraph.
    var context = Context()
    /// The style of the text added next.
    var style: Run.Style = []
    /// Set at the start of a list item: the next paragraph carries its marker, later ones in the item are `continued`.
    var freshItem = false
    var itemNumber: Int?
    /// The start of the last caption paragraph and how many there were, so a reader can tie a figure to its caption.
    private(set) var captionStart: Int?
    /// The last paragraph that was cut: its whole text and where it starts.
    private(set) var lastLine = ""
    private(set) var lastLineStart = -1
    private(set) var captionCount = 0

    // The paragraph in progress, offsets relative to its start.
    private var cur = ""
    private var curLength = 0
    private var curStart = 0
    private var curProps = Context()
    private var curContinued = false
    private var curNumber: Int?
    private var curRuns: [(start: Int, end: Int, style: Run.Style)] = []
    private var curNotes: [(rel: Int, label: String, key: String)] = []
    private var spacePending = false

    /// Where the next paragraph starts (or would start).
    var nextStart: Int { text.isEmpty ? 0 : length + 1 }
    /// Where an `id` placed now lands: the open paragraph if it has text, else the next paragraph.
    var anchorOffset: Int { cur.isEmpty ? nextStart : curStart }
    /// The offset after the last character added.
    var caret: Int { cur.isEmpty ? nextStart : curStart + curLength }
    /// The last character of the open paragraph, if any.
    var lastCharacter: Character? { spacePending ? " " : cur.last }
    var isOpen: Bool { !cur.isEmpty }

    mutating func add(_ s: String) {
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0xAD, 0x200B...0x200D, 0x2060, 0xFEFF: continue
            default: break
            }
            if scalar.properties.isWhitespace { spacePending = !cur.isEmpty; continue }
            if cur.isEmpty { begin() }
            let space = spacePending
            if space { cur.unicodeScalars.append(" "); curLength += 1; spacePending = false }
            let from = curLength
            cur.unicodeScalars.append(scalar)
            curLength += scalar.utf16.count
            if !style.isEmpty, curProps.kind != .heading, curProps.kind != .code {
                // A space between two stretches of one style belongs to the run; it never starts one.
                if let last = curRuns.last, last.style == style, last.end == from - (space ? 1 : 0) {
                    curRuns[curRuns.count - 1].end = curLength
                } else {
                    curRuns.append((from, curLength, style))
                }
            }
        }
    }

    private mutating func begin() {
        curStart = nextStart
        curProps = context
        curRuns = []
        curNotes = []
        curNumber = nil
        curContinued = false
        if curProps.kind == .listItem {
            if freshItem { curNumber = itemNumber; freshItem = false } else { curContinued = true }
        }
        for index in waiting { figures[index].at = curStart }
        waiting = []
    }

    /// A paragraph break.
    mutating func flush() {
        spacePending = false
        guard !cur.isEmpty else { return }
        let line = cur, props = curProps
        let pieces = Book.pieces(of: line)
        lastLine = line
        lastLineStart = text.isEmpty ? 0 : length + 1
        var starts: [Int] = []
        for (k, piece) in pieces.enumerated() {
            let start = text.isEmpty ? 0 : length + 1
            starts.append(start)
            if !text.isEmpty { text += "\n"; length += 1 }
            text += line.slice(piece.lowerBound, piece.upperBound)
            length += piece.count
            let continued = k > 0 || curContinued
            if props.kind != .paragraph || props.quote > 0 || continued {
                blocks.append(Block(at: start, kind: props.kind, level: props.level, number: k == 0 ? curNumber : nil, quote: props.quote, continued: continued))
            }
            if props.kind == .caption { captionStart = start; captionCount += 1 }
            for run in curRuns {
                let from = max(run.start, piece.lowerBound), to = min(run.end, piece.upperBound)
                if to > from { runs.append(Run(at: start + from - piece.lowerBound, length: to - from, style: run.style)) }
            }
        }
        for note in curNotes where !pieces.isEmpty {
            // A marker in a gap between two pieces (a cut space) goes to the end of the piece before it.
            let k = pieces.firstIndex { note.rel <= $0.upperBound } ?? pieces.count - 1
            pending.append((starts[k] + max(note.rel, pieces[k].lowerBound) - pieces[k].lowerBound, note.label, note.key))
        }
        cur = ""
        curLength = 0
        curRuns = []
        curNotes = []
    }

    /// An image above the next paragraph that starts. Returns its index in `figures`.
    @discardableResult
    mutating func addFigure(asset: String, alt: String?, width: Int? = nil, height: Int? = nil, identity: String? = nil, sourceIndex: Int? = nil) -> Int {
        figures.append(Figure(at: -1, asset: asset, alt: alt, width: width, height: height, identity: identity, sourceIndex: sourceIndex))
        waiting.append(figures.count - 1)
        return figures.count - 1
    }

    mutating func setCaption(of figure: Int, to start: Int) { figures[figure].caption = start }

    /// A note marker at the end of the word before it. A marker that opens a paragraph follows the last word of the paragraph before,
    /// so it is drawn (a marker at the start of a paragraph has no word to sit beside).
    mutating func addNoteReference(label: String, key: String) {
        if cur.isEmpty { pending.append((length, label, key)) } else { curNotes.append((curLength, label, key)) }
    }

    mutating func setNote(body: String, for key: String) { if bodies[key] == nil { bodies[key] = body } }

    /// The notes whose body was found. A body that starts with its own marker ("1. The text") loses it.
    func notes() -> [Note] {
        pending.compactMap { p in
            guard let body = bodies[p.key].map({ Self.withoutLabel($0, p.label) }), !body.isEmpty else { return nil }
            return Note(at: min(p.at, length), label: p.label, text: body)
        }
    }

    private static func withoutLabel(_ body: String, _ label: String) -> String {
        for candidate in [label, label.trimmingCharacters(in: CharacterSet(charactersIn: "[]() "))] where !candidate.isEmpty && body.hasPrefix(candidate) {
            let rest = body.dropFirst(candidate.count)
            if let c = rest.first, !c.isLetter, !c.isNumber {
                return String(rest.drop { $0 == "." || $0 == ":" || $0 == ")" || $0 == "]" || $0.isWhitespace && $0 != "\n" })
            }
        }
        return body
    }

    /// Ends the text. Figures without a paragraph after them sit at the end.
    mutating func finish() -> (text: String, structure: Structure) {
        flush()
        for index in waiting { figures[index].at = length }
        waiting = []
        var structure = Structure(blocks: blocks, runs: runs, figures: figures.filter { $0.at >= 0 }, notes: notes())
        structure.notes.sort { $0.at < $1.at }
        return (text, structure)
    }
}
