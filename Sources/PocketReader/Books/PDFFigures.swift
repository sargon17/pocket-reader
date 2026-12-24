import CoreGraphics
import Foundation
import PDFKit
import ReaderCore
import AppKit

/// Drawn pictures and tables: the boxes of the paths a page paints, from one pass through its content stream.
/// What counts as a chart or a table is decided in ReaderCore (`PDFFigures`); this only gathers the boxes.
enum PDFPaths {
    /// More than this many paths on a page is a map or an engraving: not read.
    static let limit = 8000

    /// The painted paths of a page, one box for each subpath, in the page's units measured down from the top of the crop box, and the boxes
    /// in which the page draws raster images, in the page's own coordinates (origin bottom left).
    static func scan(_ page: PDFPage, crop: CGRect) -> (paths: [PDFPath], images: [CGRect]) {
        guard let pageRef = page.pageRef, let table = CGPDFOperatorTableCreate() else { return ([], []) }
        let state = Walk(crop: crop)
        install(table)
        let content = CGPDFContentStreamCreateWithPage(pageRef)
        run(content, table, state)
        CGPDFContentStreamRelease(content)
        CGPDFOperatorTableRelease(table)
        return (state.overflow ? [] : state.out, state.images)
    }

    /// Adds the drawn regions of a page as pictures: charts and diagrams, and tables. Pictures that lie inside one are given up to it.
    /// Returns the new boxes (the old ones inside a region are removed from `images`).
    static func figures(on layout: PDFPageLayout, number: Int, images: inout [PDFImage]) {
        let regions = PDFFigures.regions(in: layout)
        guard !regions.isEmpty else { return }
        images.removeAll { image in
            regions.contains { r in
                let cx = image.x + image.width / 2, cy = image.y + image.height / 2
                return cx >= r.x && cx <= r.x + r.width && cy >= r.y && cy <= r.y + r.height
            }
        }
        for (k, r) in regions.enumerated() {
            images.append(PDFImage(asset: "p\(number)-v\(k + 1).jpg", x: max(r.x, 0), y: max(r.y, 0), width: min(r.width, layout.width - max(r.x, 0)),
                                   height: min(r.height, layout.height - max(r.y, 0)), table: r.isTable))
        }
    }
}

// MARK: the walk

fileprivate final class Walk {
    let crop: CGRect
    var matrix = CGAffineTransform.identity
    var stack: [CGAffineTransform] = []
    var subs: [(minX: Double, minY: Double, maxX: Double, maxY: Double, curved: Bool)] = []
    var current: (minX: Double, minY: Double, maxX: Double, maxY: Double, curved: Bool)?
    var point: CGPoint?
    var out: [PDFPath] = []
    var images: [CGRect] = []
    var overflow = false
    var content: CGPDFContentStreamRef?
    var depth = 0
    var forms = 0
    init(crop: CGRect) { self.crop = crop }

    func begin(_ p: CGPoint) {
        finish()
        let q = p.applying(matrix)
        current = (q.x, q.y, q.x, q.y, false)
        point = q
    }
    func extend(_ p: CGPoint, curve: Bool) {
        let q = p.applying(matrix)
        guard var c = current else { begin(p); return }
        if !curve, let last = point, abs(q.x - last.x) > 0.02, abs(q.y - last.y) > 0.02 { c.curved = true }
        if curve { c.curved = true }
        c.minX = min(c.minX, q.x); c.minY = min(c.minY, q.y); c.maxX = max(c.maxX, q.x); c.maxY = max(c.maxY, q.y)
        current = c
        point = q
    }
    func rect(_ r: CGRect) {
        finish()
        let a = r.applying(matrix)
        // A turned page or a skew is not a rectangle any more, but its box still is the right size.
        subs.append((a.minX, a.minY, a.maxX, a.maxY, false))
        point = nil
    }
    func finish() {
        if let c = current { subs.append(c) }
        current = nil
    }
    func paint(filled: Bool) {
        finish()
        for s in subs {
            if out.count >= PDFPaths.limit { overflow = true; break }
            let w = s.maxX - s.minX, h = s.maxY - s.minY
            guard w <= crop.width * 1.5, h <= crop.height * 1.5 else { continue }
            out.append(PDFPath(x: s.minX - crop.minX, y: crop.maxY - s.maxY, width: w, height: h, curved: s.curved, filled: filled))
        }
        subs.removeAll(keepingCapacity: true)
        point = nil
    }
    func discard() { current = nil; subs.removeAll(keepingCapacity: true); point = nil }
}

nonisolated private func walkOf(_ info: UnsafeMutableRawPointer?) -> Walk? { info.map { Unmanaged<Walk>.fromOpaque($0).takeUnretainedValue() } }

nonisolated private func run(_ content: CGPDFContentStreamRef, _ table: CGPDFOperatorTableRef, _ state: Walk) {
    let saved = state.content
    state.content = content
    let scanner = CGPDFScannerCreate(content, table, Unmanaged.passUnretained(state).toOpaque())
    CGPDFScannerScan(scanner)
    CGPDFScannerRelease(scanner)
    state.content = saved
}

nonisolated private func numbers(_ scanner: CGPDFScannerRef, _ count: Int) -> [CGFloat]? {
    var v = [CGPDFReal](repeating: 0, count: count)
    for i in (0..<count).reversed() { guard CGPDFScannerPopNumber(scanner, &v[i]) else { return nil } }
    return v.map { CGFloat($0) }
}

nonisolated private func install(_ table: CGPDFOperatorTableRef) {
    CGPDFOperatorTableSetCallback(table, "q") { _, info in guard let w = walkOf(info) else { return }; w.stack.append(w.matrix) }
    CGPDFOperatorTableSetCallback(table, "Q") { _, info in guard let w = walkOf(info), let last = w.stack.popLast() else { return }; w.matrix = last }
    CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
        guard let w = walkOf(info), let v = numbers(scanner, 6) else { return }
        w.matrix = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]).concatenating(w.matrix)
    }
    CGPDFOperatorTableSetCallback(table, "m") { scanner, info in
        guard let w = walkOf(info), let v = numbers(scanner, 2) else { return }
        w.begin(CGPoint(x: v[0], y: v[1]))
    }
    CGPDFOperatorTableSetCallback(table, "l") { scanner, info in
        guard let w = walkOf(info), let v = numbers(scanner, 2) else { return }
        w.extend(CGPoint(x: v[0], y: v[1]), curve: false)
    }
    CGPDFOperatorTableSetCallback(table, "c") { scanner, info in
        guard let w = walkOf(info), let v = numbers(scanner, 6) else { return }
        w.extend(CGPoint(x: v[0], y: v[1]), curve: true)
        w.extend(CGPoint(x: v[2], y: v[3]), curve: true)
        w.extend(CGPoint(x: v[4], y: v[5]), curve: true)
    }
    for op in ["v", "y"] {
        CGPDFOperatorTableSetCallback(table, op) { scanner, info in
            guard let w = walkOf(info), let v = numbers(scanner, 4) else { return }
            w.extend(CGPoint(x: v[0], y: v[1]), curve: true)
            w.extend(CGPoint(x: v[2], y: v[3]), curve: true)
        }
    }
    CGPDFOperatorTableSetCallback(table, "re") { scanner, info in
        guard let w = walkOf(info), let v = numbers(scanner, 4) else { return }
        w.rect(CGRect(x: v[0], y: v[1], width: v[2], height: v[3]).standardized)
    }
    for op in ["S", "s"] { CGPDFOperatorTableSetCallback(table, op) { _, info in walkOf(info)?.paint(filled: false) } }
    for op in ["f", "F", "f*", "B", "B*", "b", "b*"] { CGPDFOperatorTableSetCallback(table, op) { _, info in walkOf(info)?.paint(filled: true) } }
    CGPDFOperatorTableSetCallback(table, "n") { _, info in walkOf(info)?.discard() }
    // A raster image draws a unit square; a form is a content stream of its own, drawn with its own matrix (charts are often one).
    CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
        guard let w = walkOf(info) else { return }
        var name: UnsafePointer<CChar>?
        guard CGPDFScannerPopName(scanner, &name), let name, let parent = w.content,
              let object = CGPDFContentStreamGetResource(parent, "XObject", name) else { return }
        var xobject: CGPDFStreamRef?
        guard CGPDFObjectGetValue(object, .stream, &xobject), let xobject, let dictionary = CGPDFStreamGetDictionary(xobject) else { return }
        var subtype: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype else { return }
        if String(cString: subtype) == "Image" {
            // A stencil mask paints one colour through a shape (signatures, rules, logos): not a picture. Only the page's own pictures count.
            var stencil: CGPDFBoolean = 0
            if w.depth == 0, !(CGPDFDictionaryGetBoolean(dictionary, "ImageMask", &stencil) && stencil != 0) {
                w.images.append(CGRect(x: 0, y: 0, width: 1, height: 1).applying(w.matrix))
            }
            return
        }
        guard String(cString: subtype) == "Form", w.depth < 4, w.forms < 400, !w.overflow else { return }
        var resources: CGPDFDictionaryRef?
        CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources)
        var matrix = w.matrix
        var array: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(dictionary, "Matrix", &array), let array, CGPDFArrayGetCount(array) == 6 {
            var m = [CGPDFReal](repeating: 0, count: 6)
            for i in 0..<6 { CGPDFArrayGetNumber(array, i, &m[i]) }
            matrix = CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5]).concatenating(w.matrix)
        }
        guard let table = CGPDFOperatorTableCreate() else { return }
        install(table)
        let content = CGPDFContentStreamCreateWithStream(xobject, resources ?? dictionary, parent)
        let (outer, stack) = (w.matrix, w.stack)
        w.matrix = matrix
        w.stack = []
        w.depth += 1
        w.forms += 1
        w.discard()
        run(content, table, w)
        w.depth -= 1
        w.matrix = outer
        w.stack = stack
        CGPDFContentStreamRelease(content)
        CGPDFOperatorTableRelease(table)
    }
}

/// Cuts a picture of a PDF out of the kept source file when it is first needed, and keeps it as a file. The import does not wait for pictures:
/// on a page full of paths, drawing one takes longer than reading all the text.
actor PictureCutter {
    static let shared = PictureCutter()
    private var running: [URL: Task<Void, Never>] = [:]

    /// Returns when the picture is at `url`, or cannot be made. Two askers for one picture share the work; different pictures are cut at once.
    func ensure(_ url: URL, _ region: PageBox) async {
        if let task = running[url] { return await task.value }
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        // Low, so pictures further on do not hold up the voice; a cell on screen that waits for this one raises it.
        let task = Task.detached(priority: .utility) { Self.cut(region, to: url) }
        running[url] = task
        await task.value
        running[url] = nil
    }

    private static func cut(_ region: PageBox, to url: URL) {
        let source = BookFiles.pdf(ofPicture: url)
        // Each cut opens the document for itself: one is not safe to share.
        guard let page = PDFDocument(url: source)?.page(at: region.page),
              let data = autoreleasepool(invoking: { draw(region, of: page) }) else { return Log.info("picture not cut") }
        do {
            // The book may have been deleted in the meantime.
            guard FileManager.default.fileExists(atPath: source.path) else { return }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch { Log.info("picture not saved: \(error)") }
    }

    private static func draw(_ region: PageBox, of page: PDFPage) -> Data? {
        let crop = page.bounds(for: .cropBox), scale = region.scale(longEdge: Assets.longEdge), size = region.pixels(longEdge: Assets.longEdge)
        guard let ref = page.pageRef,
              let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
        // The top left corner of the region goes to the top left corner of the picture.
        context.translateBy(x: 0, y: CGFloat(size.height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -region.x, y: region.y - crop.height)
        context.concatenate(ref.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: crop.size), rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(ref)
        return context.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) }
    }
}
