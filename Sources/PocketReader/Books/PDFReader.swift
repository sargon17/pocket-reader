import CoreGraphics
import Foundation
import PDFKit
import PDFSelectionFonts
import ReaderCore
import AppKit

/// What PDFKit and Core Graphics can tell about a page: its lines with fonts and places, and where raster pictures are drawn.
/// The reading of those lines into text is `PDFText.build` in ReaderCore.
enum PDFReader {
    /// The lines and pictures of every page. A long document is read in blocks of 32 pages, several at once, each by its own `PDFDocument` (one is not safe to share).
    /// A page is read on its own, so the blocks make no difference to the text.
    static func layouts(of document: PDFDocument) -> [PDFPageLayout] {
        let count = document.pageCount, block = 32
        guard count > block, let url = document.documentURL else { return layouts(of: document, pages: 0..<count) }
        let blocks = Array(stride(from: 0, to: count, by: block))
        let done = Blocks(blocks.count)
        DispatchQueue.concurrentPerform(iterations: blocks.count) { k in
            done.set(k, PDFDocument(url: url).map { layouts(of: $0, pages: blocks[k]..<min(blocks[k] + block, count)) } ?? [])
        }
        // A block that could not be opened is read here, one by one.
        return blocks.indices.flatMap { k -> [PDFPageLayout] in
            let part = done.get(k)
            return part.isEmpty ? layouts(of: document, pages: blocks[k]..<min(blocks[k] + block, count)) : part
        }
    }

    private final class Blocks: @unchecked Sendable {
        private let lock = NSLock()
        private var parts: [[PDFPageLayout]]
        init(_ count: Int) { parts = Array(repeating: [], count: count) }
        func set(_ k: Int, _ layouts: [PDFPageLayout]) { lock.withLock { parts[k] = layouts } }
        func get(_ k: Int) -> [PDFPageLayout] { lock.withLock { parts[k] } }
    }

    private static func layouts(of document: PDFDocument, pages: Range<Int>) -> [PDFPageLayout] {
        pages.map { i in autoreleasepool { document.page(at: i).map { layout(of: $0, number: i + 1) } ?? PDFPageLayout(width: 1, height: 1, lines: []) } }
    }

    private static func layout(of page: PDFPage, number: Int) -> PDFPageLayout {
        let crop = page.bounds(for: .cropBox)
        var layout = PDFPageLayout(width: crop.width, height: crop.height, lines: textLines(of: page, crop: crop))
        guard page.rotation == 0 else { return layout }
        // One pass through the page's content stream gives its raster pictures and its painted paths; charts, diagrams and tables
        // become pictures like the raster ones. The paths are kept in the layout for figure detection and shaded text boxes.
        let found = PDFPaths.scan(page, crop: crop)
        for (k, rect) in found.images.enumerated() {
            let box = rect.intersection(crop)
            guard !box.isNull, box.width > 1, box.height > 1 else { continue }
            layout.images.append(PDFImage(asset: "p\(number)-\(k + 1).jpg", x: box.minX - crop.minX, y: crop.maxY - box.maxY, width: box.width, height: box.height))
        }
        layout.paths = found.paths
        PDFPaths.figures(on: layout, number: number, images: &layout.images)
        layout.keepBoxBackgrounds()
        return layout
    }

    // MARK: text

    /// A raised note number: digits that touch the end of a word or of a sentence (not a time, a decimal or a thousands group), or begin a line.
    private static let marker = try! NSRegularExpression(
        pattern: #"(?<=\p{L})\d{1,3}(?=[\s\p{P}]|$)|(?<=[^\d\s][.,;:!?”’"\)\]])\d{1,3}(?=[\s\p{P}]|$)|^\d{1,3}(?=\D)"#)

    private struct Found {
        var selection: PDFSelection
        var text: String
        var box: CGRect
        /// Where the line starts among the characters of the page, the index space of `characterBounds`.
        var start: Int
        var charWidth: CGFloat { box.width / CGFloat(max(text.count, 1)) }
    }

    /// The lines of a page with the size of their letters. Asking PDFKit for the fonts of every line costs more than the rest of the
    /// import together, so only some lines are asked: those whose box differs from the usual one, and, low on the page, those that
    /// look like footnotes. Three usual lines tell the body size.
    private static func textLines(of page: PDFPage, crop: CGRect) -> [PDFLine] {
        guard let selection = page.selection(for: crop) else { return [] }
        var found: [Found] = []
        for line in selection.selectionsByLine() {
            let box = line.bounds(for: page)
            guard !box.isEmpty, let string = line.string else { continue }
            let text = string.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).joined(separator: " ")
            guard !text.isEmpty else { continue }
            found.append(Found(selection: line, text: text, box: box, start: line.numberOfTextRanges(on: page) > 0 ? line.range(at: 0, on: page).location : NSNotFound))
        }
        guard !found.isEmpty else { return [] }
        let heights = found.map(\.box.height).sorted()
        let usual = heights[heights.count / 2]
        let foot = crop.minY + 0.28 * crop.height
        func isTall(_ line: Found) -> Bool { abs(line.box.height - usual) <= 0.04 * usual }
        // A footnote line has a box as tall as body text (its raised number makes up the difference), but its letters are narrower.
        let widths = found.filter { isTall($0) && $0.text.count >= 20 && $0.box.midY > foot }.map(\.charWidth).sorted()
        let usualWidth = widths.isEmpty ? 0 : widths[widths.count / 2]
        func isUsual(_ line: Found) -> Bool {
            guard isTall(line) else { return false }
            guard line.box.midY <= foot else { return true }
            let first = line.text.first!
            let narrow = line.text.count >= 20 && usualWidth > 0 && line.charWidth < 0.93 * usualWidth
            return !(first.isNumber || "*∗†‡§¶".contains(first)) && !narrow
        }
        let samples = found.filter { isUsual($0) && $0.text.count >= 20 }.prefix(3).compactMap { line -> Double? in
            PRAttributedString(line.selection).flatMap { fonts(of: $0, in: NSRange(location: 0, length: $0.length), fallback: 0).first?.size }
        }.sorted()
        let body: Double? = samples.isEmpty ? nil : samples[samples.count / 2]
        let whole = (page.string ?? "") as NSString
        return found.compactMap { line in
            var spans: [PDFSpan] = []
            if let body, isUsual(line) {
                spans = markers(in: line.text, at: line.start, whole: whole, size: body, page: page)
            } else if let attributed = PRAttributedString(line.selection) {
                spans = fonts(of: attributed, in: NSRange(location: 0, length: attributed.length), fallback: line.box.height / 1.1)
            }
            if spans.isEmpty { spans = [PDFSpan(line.text, size: line.box.height / 1.1)] }
            spans = trimmed(spans)
            guard !spans.isEmpty else { return nil }
            return PDFLine(spans: spans, x: line.box.minX - crop.minX, y: crop.maxY - line.box.maxY, width: line.box.width, height: line.box.height)
        }
    }

    /// The text of a line of usual size as spans; digits that are set smaller than the line are cut out as spans of their own.
    /// A digit is small when PDFKit gives its font a size well below that of the line.
    private static func markers(in text: String, at index: Int, whole: NSString, size: Double, page: PDFPage) -> [PDFSpan] {
        let ns = text as NSString
        let matches = marker.matches(in: text, range: NSRange(location: 0, length: ns.length))
        // The line must start there: checked against its text.
        var start = -1
        if !matches.isEmpty, index != NSNotFound, index >= 0, index + ns.length <= min(whole.length, page.numberOfCharacters),
           whole.substring(with: NSRange(location: index, length: min(8, ns.length))) == ns.substring(to: min(8, ns.length)) { start = index }
        var spans: [PDFSpan] = []
        var from = 0
        if start >= 0 {
            for match in matches {
                // The character at that place of the page is the digit, and it is set small.
                let at = start + match.range.location
                guard whole.substring(with: NSRange(location: at, length: match.range.length)) == ns.substring(with: match.range) else { continue }
                guard let raised = PRAttributedString(page.selection(for: NSRange(location: at, length: match.range.length))),
                      let digitSize = fonts(of: raised, in: NSRange(location: 0, length: raised.length), fallback: 0).first?.size, digitSize > 0, digitSize < 0.8 * size else { continue }
                if match.range.location > from { spans.append(PDFSpan(ns.substring(with: NSRange(location: from, length: match.range.location - from)), size: size)) }
                spans.append(PDFSpan(ns.substring(with: match.range), size: digitSize))
                from = match.range.location + match.range.length
            }
        }
        if from < ns.length { spans.append(PDFSpan(ns.substring(from: from), size: size)) }
        return spans
    }

    private static func fonts(of text: NSAttributedString, in part: NSRange, fallback: CGFloat) -> [PDFSpan] {
        var out: [PDFSpan] = []
        let whole = text.string as NSString
        text.enumerateAttribute(.font, in: part) { value, range, _ in
            let piece = whole.substring(with: range).components(separatedBy: .newlines).joined(separator: " ")
            guard !piece.isEmpty else { return }
            let font = value as? NSFont
            let size = Double(font?.pointSize ?? fallback), bold = font.map(isBold) ?? false
            if let last = out.last, last.size == size, last.bold == bold { out[out.count - 1].text += piece } else { out.append(PDFSpan(piece, size: size, bold: bold)) }
        }
        return out
    }

    private static func isBold(_ font: NSFont) -> Bool {
        if font.fontDescriptor.symbolicTraits.contains(.bold) { return true }
        let name = font.fontName.lowercased()
        return ["bold", "black", "heavy", "semibold", "demi", "-medi"].contains { name.contains($0) }
    }

    private static func trimmed(_ spans: [PDFSpan]) -> [PDFSpan] {
        var spans = spans
        while let first = spans.first, first.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { spans.removeFirst() }
        while let last = spans.last, last.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { spans.removeLast() }
        if !spans.isEmpty {
            spans[0].text = String(spans[0].text.drop { $0.isWhitespace })
            while spans[spans.count - 1].text.last?.isWhitespace == true { spans[spans.count - 1].text.removeLast() }
        }
        return spans
    }
}
