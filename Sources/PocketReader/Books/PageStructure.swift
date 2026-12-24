import Foundation
import ReaderCore

/// How the open text is set, as Blood takes it (`pr_page_set_structure`, ui/CONTRACT.md): the same parts as
/// `Structure`, counted in paragraphs. The pictures and notes keep their order, so Blood's index finds them.
struct PageStructure: Encodable, Equatable {
    struct Block: Encodable, Equatable {
        var row: Int
        var role: String
        var level: Int
        var marker: String?
        var quote: Int
        var continued: Bool
    }
    struct Emphasis: Encodable, Equatable { var row, at, len, style: Int }
    struct NoteMark: Encodable, Equatable { var row, at: Int; var label: String }
    struct Picture: Encodable, Equatable { var row: Int; var w, h: Double; var path: String; var ready: Bool }

    private(set) var blocks: [Block] = []
    private(set) var runs: [Emphasis] = []
    private(set) var notes: [NoteMark] = []
    private(set) var figures: [Picture] = []

    /// What the events' indexes mean.
    private(set) var noteTexts: [Note] = []
    private(set) var pictures: [Figure] = []

    private enum CodingKeys: String, CodingKey { case blocks, runs, notes, figures }

    /// `file` is where a picture is, or will be.
    init(book: Book, structure: Structure, file: (Figure) -> URL) {
        let paragraphs = book.paragraphs
        guard !paragraphs.isEmpty else { return }
        for block in structure.blocks {
            let row = book.paragraph(at: block.at)
            let role: String, level: Int
            var marker: String?
            switch block.kind {
            case .paragraph: (role, level) = ("body", 0)
            case .heading: (role, level) = ("heading", min(max(block.level, 1), 4))
            case .listItem:
                (role, level) = ("item", min(max(block.level, 1), 3))
                if !block.continued { marker = block.number.map { "\($0)." } ?? "•" }
            case .code: (role, level) = ("code", 0)
            case .caption: (role, level) = ("caption", 0)
            }
            blocks.append(Block(row: row, role: role, level: level, marker: marker, quote: min(block.quote, 4), continued: block.continued))
        }
        markProgramText(paragraphs)
        for run in structure.runs {
            let row = book.paragraph(at: run.at)
            runs.append(Emphasis(row: row, at: run.at - paragraphs[row].start, len: run.length, style: run.style.rawValue))
        }
        for note in structure.notes {
            // A note stands after the character before it: one at a paragraph's start belongs to the end of the last one.
            let row = book.paragraph(at: max(note.at - 1, 0))
            notes.append(NoteMark(row: row, at: min(max(note.at - paragraphs[row].start, 0), paragraphs[row].length), label: note.label))
            noteTexts.append(note)
        }
        // A picture of a few pixels is a spacer.
        for figure in structure.figures where (figure.width ?? 100) >= 8 || (figure.height ?? 100) >= 8 {
            let url = file(figure)
            // A picture of a PDF is cut out of its page when it first shows.
            let ready = figure.region == nil || FileManager.default.fileExists(atPath: url.path)
            figures.append(Picture(row: figure.at >= book.length ? paragraphs.count : book.paragraph(at: figure.at),
                                   w: Double(figure.width ?? 0), h: Double(figure.height ?? 0), path: url.path, ready: ready))
            pictures.append(figure)
        }
    }

    /// Verse in `<pre>` stays in the page's typeface; only a run of lines full of program symbols is set in monospace.
    private mutating func markProgramText(_ paragraphs: [Book.Paragraph]) {
        var start = 0
        while start < blocks.count {
            guard blocks[start].role == "code" else { start += 1; continue }
            var end = start + 1
            while end < blocks.count, blocks[end].role == "code", blocks[end].row == blocks[end - 1].row + 1 { end += 1 }
            if Self.looksLikeCode(blocks[start..<end].map { paragraphs[$0.row].text }) { for i in start..<end { blocks[i].role = "mono" } }
            start = end
        }
    }

    static func looksLikeCode(_ lines: [String]) -> Bool {
        let symbols = Set("{}[]()<>;=_*/\\|#$&^~+")
        var hits = 0
        for line in lines {
            let chars = line.filter { $0 != " " }
            guard !chars.isEmpty else { continue }
            if Double(chars.filter(symbols.contains).count) / Double(chars.count) > 0.06 || line.contains("://") || line.contains("->") { hits += 1 }
        }
        return Double(hits) >= 0.4 * Double(max(lines.count, 1))
    }
}
