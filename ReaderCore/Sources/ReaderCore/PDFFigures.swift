import Foundation

/// One painted path of a PDF page as a box (one box for each subpath), in points, `y` measured down from the top of the page.
public struct PDFPath: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    /// Whether the path bends: it has a curve, or a straight stretch that is neither level nor upright.
    public var curved: Bool
    public var filled: Bool

    public init(x: Double, y: Double, width: Double, height: Double, curved: Bool = false, filled: Bool = false) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.curved = curved
        self.filled = filled
    }

    var maxX: Double { x + width }
    var maxY: Double { y + height }
    /// A line, as a table or an underline has: thin, long enough, and straight.
    var isRule: Bool { !curved && min(width, height) <= 1.5 && max(width, height) >= 6 }
    var level: Bool { isRule && width > height }
}

/// A part of a page that is drawn, not written: the box of a chart or diagram, or of a table.
/// `isTable` also marks a figure framed under its caption: either way the caption stands above the picture.
public struct PDFRegion: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var isTable: Bool

    var maxX: Double { x + width }
    var maxY: Double { y + height }
}

/// Finds charts, diagrams and tables on a page from the boxes of its painted paths and the boxes of its text lines.
/// Plain data in, plain data out; the page scan itself is in the app.
///
/// A caption with a rule under it and a closing rule of the same span is the frame books set their figures and tables in:
/// all of it is the picture, whatever it holds. Otherwise a table is a stack of level rules (top, below the header, bottom) that share a column, with the text between them.
/// A chart is a cluster of nearby paths that is more than rules: curves, many small marks, or bars. A cluster with a
/// "Figure N" line right above or below it needs less. The text lines inside a region, and the small labels around it
/// (tick numbers, axis names, legend words), belong to the picture; a caption never does.
public enum PDFFigures {
    public static func regions(in page: PDFPageLayout) -> [PDFRegion] {
        let body = bodySize(page.lines)
        let framed = framedRegions(in: page) + sidewaysRegions(in: page)
        var rest = page
        rest.paths = page.paths.filter { p in
            !framed.contains { p.x + p.width / 2 >= $0.x && p.x + p.width / 2 <= $0.maxX && p.y + p.height / 2 >= $0.y && p.y + p.height / 2 <= $0.maxY }
        }
        let tables = tableRegions(in: rest, body: body)
        return framed + tables + plotRegions(in: rest, body: body, avoiding: framed + tables)
    }

    /// The text size most letters have on the page.
    static func bodySize(_ lines: [PDFLine]) -> Double {
        var weight: [Int: Int] = [:]
        for line in lines { weight[Int((line.size * 4).rounded()), default: 0] += line.text.count }
        let best = weight.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        return best.map { max(Double($0) / 4, 6) } ?? 10
    }

    // MARK: captions

    /// The label a caption begins with: "Figure 2.4", "FIG. 3", "TABLE IV". After the number comes the end of the line, "|", ":", a
    /// period or a title in capitals; a sentence that only refers to a figure ("Figure 2 shows…", "Figure 2, which…") goes on otherwise.
    private static let label = #"^\s*(FIGURE|Figure|FIG\.|Fig\.|Fig|TABLE|Table)\s*(\d+|[IVX]+|[A-Z](?=[.\-–]\d))([.\-–]\d+)*"#
    private static let captionPattern = label + #"(\s*[|:]|\.?\s*$|\.\s|\s+(?=[\p{Lu}(“"]))"#

    static func isCaption(_ text: String) -> Bool { RegexCache.shared.has(captionPattern, in: text) }

    static func isTableCaption(_ text: String) -> Bool { isCaption(text) && text.drop { $0.isWhitespace }.hasPrefix("T") }

    static func isFigureCaption(_ text: String) -> Bool { isCaption(text) && !isTableCaption(text) }

    /// A label and nothing after it, as the end of a sentence that wraps looks ("…is shown in / Table 9.1.").
    static func isBareLabel(_ text: String) -> Bool { RegexCache.shared.has(label + #"\.?\s*$"#, in: text) }

    private static func isSource(_ text: String) -> Bool { RegexCache.shared.has(#"^(Sources?|NB)\s*:"#, in: text) }

    private static func overlap(_ a0: Double, _ a1: Double, _ b0: Double, _ b1: Double) -> Double { max(0, min(a1, b1) - max(a0, b0)) }

    private static func center(_ line: PDFLine) -> (x: Double, y: Double) { (line.x + line.width / 2, line.y + line.height / 2) }

    /// A line of running prose: long, and mostly words.
    private static func prose(_ line: PDFLine, body: Double) -> Bool {
        let words = line.text.split(separator: " ")
        return line.text.count >= 50 && words.filter { $0.contains(where: \.isLetter) }.count >= 8 && words.filter { $0.contains(where: \.isNumber) }.count <= 1 && line.size >= 0.85 * body
            && !Set(words.map { $0.lowercased() }).isDisjoint(with: ["the", "of", "and", "to", "is", "we", "in", "that", "for", "a", "was", "are", "with"])
    }

    // MARK: framed

    /// A caption, a level rule right under it, the content, and the last rule of the same span before anything that is not content:
    /// another caption, wide lines of text set larger than the caption, or full lines of prose as large. A table left open at the foot of a page has
    /// shaded rows instead of the closing rule. The "Source:" lines under the frame belong to the picture too.
    static func framedRegions(in page: PDFPageLayout) -> [PDFRegion] {
        let lines = page.lines.filter { !$0.vertical }
        let captions = lines.filter { isCaption($0.text) }
        guard !captions.isEmpty else { return [] }
        let rules = page.paths.filter { $0.level && $0.width >= 0.3 * page.width }.sorted { $0.y < $1.y }
        var out: [PDFRegion] = []
        for caption in captions {
            guard let top = rules.first(where: { $0.y >= caption.bottom - 2 && $0.y - caption.bottom <= 3 * caption.size && $0.x - 6 <= caption.x && caption.x < $0.maxX }) else { continue }
            func within(_ line: PDFLine) -> Bool { let x = center(line).x; return x >= top.x - 4 && x <= top.maxX + 4 }
            let below = lines.filter { within($0) && center($0).y > top.y }
            let ends = below.filter { line in
                // Labels may be larger than the caption; running text is wide.
                isCaption(line.text) || isSource(line.text)
                    || (line.size >= caption.size - 0.5 && line.text.split(separator: " ").count >= 3 && ".!?".contains(line.text.last ?? " "))
                    || (line.size > caption.size + 0.5 && line.width >= 0.6 * top.width)
                    || (line.size > caption.size - 0.5 && line.width >= 0.9 * top.width && prose(line, body: caption.size))
            }
            let stop = ends.map { center($0).y }.min() ?? page.height
            var bottom = rules.last { $0.y > top.y && $0.y < stop && abs($0.x - top.x) <= 3 && abs($0.maxX - top.maxX) <= 3 }?.maxY
            let bands = page.paths.filter { $0.filled && !$0.isRule && $0.y > top.y && $0.maxY <= stop && abs($0.x - top.x) <= 3 && abs($0.maxX - top.maxX) <= 3 }
            if bands.count >= 2 {
                bottom = max(bottom ?? 0, bands.map(\.maxY).max()!)
            } else if let end = bottom, below.contains(where: { $0.y >= end - 1 && $0.y - end < 1.5 * $0.size && $0.size <= caption.size - 0.5 && !isSource($0.text) }) {
                // Small text goes on under the last rule: it only closed the header.
                bottom = nil
            }
            guard var bottom, bottom - top.y >= 2 * caption.size else { continue }
            var source: PDFLine?
            for line in below.sorted(by: { $0.y < $1.y }) where line.y >= bottom - 2 {
                if let last = source {
                    guard last.width >= 0.75 * top.width, line.y - last.bottom <= 0.8 * last.size, abs(line.size - last.size) <= 0.3 else { break }
                } else {
                    guard line.y - bottom <= 2.5 * line.size, isSource(line.text) else { break }
                }
                source = line
            }
            bottom = max(bottom, source?.bottom ?? bottom)
            let region = PDFRegion(x: top.x - 2, y: top.y - 1, width: top.width + 4, height: bottom - top.y + 3, isTable: true)
            guard region.width * region.height <= 0.9 * page.width * page.height else { continue }
            out.append(region)
        }
        return out
    }

    /// The frames of a page turned sideways (read from the bottom up), found by turning its upright lines and paths back.
    private static func sidewaysRegions(in page: PDFPageLayout) -> [PDFRegion] {
        let lines = page.lines.filter(\.vertical)
        guard lines.contains(where: { isCaption($0.text) }) else { return [] }
        let turned = PDFPageLayout(width: page.height, height: page.width,
                                   lines: lines.map { PDFLine(spans: $0.spans, x: page.height - $0.bottom, y: $0.x, width: $0.height, height: $0.width) },
                                   paths: page.paths.map { PDFPath(x: page.height - $0.maxY, y: $0.x, width: $0.height, height: $0.width, curved: $0.curved, filled: $0.filled) })
        return framedRegions(in: turned).map { PDFRegion(x: $0.y, y: page.height - $0.maxX, width: $0.height, height: $0.width, isTable: true) }
    }

    // MARK: tables

    private struct Stack {
        var rules: [PDFPath]
        var x0: Double
        var x1: Double
        var top: Double
        var bottom: Double
    }

    static func tableRegions(in page: PDFPageLayout, body: Double) -> [PDFRegion] {
        let rules = page.paths.filter { $0.level && $0.width >= 30 && $0.y > 0.07 * page.height && $0.y < 0.95 * page.height && $0.width < 0.97 * page.width }
            .sorted { $0.y < $1.y }
        var stacks: [Stack] = []
        for rule in rules {
            var joined = false
            for s in stacks.indices {
                let g = stacks[s]
                let shared = overlap(g.x0, g.x1, rule.x, rule.maxX)
                // A shorter rule inside the table's width (a rule under some columns) belongs to it; a longer one only a little.
                let inside = shared >= rule.width - 3 && rule.width >= 0.25 * (g.x1 - g.x0)
                let same = shared >= 0.85 * max(g.x1 - g.x0, rule.width) && rule.width <= 1.15 * (g.x1 - g.x0)
                guard inside || same, rule.y - g.bottom <= 0.85 * page.height else { continue }
                // Prose or a caption between two rules means they are not one table.
                let broken = page.lines.contains { line in
                    let c = center(line)
                    return c.y > g.bottom + 1 && c.y < rule.y - 1 && c.x >= g.x0 - 5 && c.x <= g.x1 + 5 && (isCaption(line.text) || prose(line, body: body))
                }
                guard !broken else { continue }
                stacks[s].rules.append(rule)
                stacks[s].x0 = min(g.x0, rule.x)
                stacks[s].x1 = max(g.x1, rule.maxX)
                stacks[s].bottom = max(g.bottom, rule.maxY)
                joined = true
                break
            }
            if !joined { stacks.append(Stack(rules: [rule], x0: rule.x, x1: rule.maxX, top: rule.y, bottom: rule.maxY)) }
        }
        var out: [PDFRegion] = []
        for s in stacks where s.rules.count >= 2 && s.bottom - s.top >= 2 * body {
            let inside = page.lines.filter { line in
                let c = center(line)
                return c.y >= s.top - 1 && c.y <= s.bottom + 1 && c.x >= s.x0 - 3 && c.x <= s.x1 + 3 && !isCaption(line.text)
            }
            guard inside.count >= 2 else { continue }
            // A row of a table has several numbers.
            let numeric = inside.filter { $0.text.split(separator: " ").filter { $0.contains(where: \.isNumber) }.count >= 2 }.count
            func caption(_ matches: (String) -> Bool) -> Bool {
                page.lines.contains { line in
                    guard matches(line.text), overlap(line.x, line.x + line.width, s.x0, s.x1) > 0.3 * min(line.width, s.x1 - s.x0) else { return false }
                    return (line.bottom <= s.top + 2 && s.top - line.bottom <= 3.5 * body) || (line.y >= s.bottom - 2 && line.y - s.bottom <= 3.5 * body)
                }
            }
            let captioned = caption(isTableCaption), figure = !captioned && caption(isFigureCaption)
            // Gridlines and ticks around curves make a chart, not a table.
            let drawn = page.paths.filter { p in
                !p.isRule && p.x >= s.x0 - 2 && p.maxX <= s.x1 + 2 && p.y >= s.top - 2 && p.maxY <= s.bottom + 2 && (p.curved || max(p.width, p.height) <= 14)
            }
            guard drawn.count < 3 else { continue }
            guard captioned || figure || (s.rules.count >= 3 && numeric >= 3 && numeric * 5 >= inside.count * 2) else { continue }
            let region = PDFRegion(x: s.x0 - 2, y: s.top - 2, width: s.x1 - s.x0 + 4, height: s.bottom - s.top + 4, isTable: !figure)
            guard region.width * region.height <= 0.7 * page.width * page.height else { continue }
            out.append(region)
        }
        return out
    }

    // MARK: charts and diagrams

    private struct Cluster {
        var x0: Double, y0: Double, x1: Double, y1: Double
        var rules = 0, curves = 0, marks = 0, bars = 0, boxes = 0, count = 0
        var sizes = Set<Int>()

        init(_ p: PDFPath) {
            x0 = p.x; y0 = p.y; x1 = p.maxX; y1 = p.maxY
            add(p)
        }

        mutating func add(_ p: PDFPath) { count += 1; classify(p) }

        mutating func classify(_ p: PDFPath) {
            if p.isRule { rules += 1; return }
            if p.curved { curves += 1; return }
            if max(p.width, p.height) <= 14 { marks += 1; return }
            if p.filled {
                // The shaded row of a table is wide and low; a bar is not.
                if p.height <= 22 && p.width >= 4 * p.height { return }
                bars += 1
                sizes.insert(Int((p.height / 3).rounded()) * 1000 + Int((p.width / 3).rounded()))
            } else {
                boxes += 1
            }
        }

        mutating func absorb(_ o: Cluster) {
            x0 = min(x0, o.x0); y0 = min(y0, o.y0); x1 = max(x1, o.x1); y1 = max(y1, o.y1)
            rules += o.rules; curves += o.curves; marks += o.marks; bars += o.bars; boxes += o.boxes; count += o.count
            sizes.formUnion(o.sizes)
        }

        var width: Double { x1 - x0 }
        var height: Double { y1 - y0 }
        var inked: Bool { curves + marks + bars + boxes > 0 || rules >= 2 }
    }

    private struct Sets {
        var parent: [Int]
        init(_ n: Int) { parent = Array(0..<n) }
        mutating func find(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        mutating func union(_ a: Int, _ b: Int) { let (x, y) = (find(a), find(b)); if x != y { parent[y] = x } }
    }

    /// Groups paths whose boxes lie within `gap` points of each other.
    private static func groups(_ paths: [PDFPath], gap: Double) -> [[Int]] {
        let order = paths.indices.sorted { paths[$0].x < paths[$1].x }
        var sets = Sets(paths.count)
        for a in 0..<order.count {
            let p = paths[order[a]]
            var b = a + 1
            while b < order.count, paths[order[b]].x <= p.maxX + gap {
                let q = paths[order[b]]
                if q.y <= p.maxY + gap, p.y <= q.maxY + gap { sets.union(order[a], order[b]) }
                b += 1
            }
        }
        var by: [Int: [Int]] = [:]
        for i in paths.indices { by[sets.find(i), default: []].append(i) }
        return by.values.sorted { $0[0] < $1[0] }
    }

    static func plotRegions(in page: PDFPageLayout, body: Double, avoiding tables: [PDFRegion]) -> [PDFRegion] {
        guard page.paths.count >= 3, page.paths.count <= 8000 else { return [] }
        let paths = page.paths.filter { p in
            if p.width >= 0.9 * page.width && p.height >= 0.9 * page.height { return false }
            if p.isRule, max(p.width, p.height) > 0.8 * min(page.width, page.height) { return false }
            return max(p.width, p.height) >= 0.5
        }
        guard paths.count >= 3 else { return [] }
        let gap = max(0.6 * body, 3)
        // Clusters of touching paths, then clusters near one another (the panels of one figure).
        var clusters: [Cluster] = groups(paths, gap: gap).map { g in
            var c = Cluster(paths[g[0]])
            for i in g.dropFirst() {
                c.absorb(Cluster(paths[i]))
            }
            return c
        }.filter { $0.width >= 12 && $0.height >= 8 && $0.inked }
        let near = 3 * body
        var merged = true
        while merged {
            merged = false
            outer: for a in clusters.indices {
                for b in clusters.indices where b > a {
                    let p = clusters[a], q = clusters[b]
                    if q.x0 <= p.x1 + near, p.x0 <= q.x1 + near, q.y0 <= p.y1 + near, p.y0 <= q.y1 + near {
                        clusters[a].absorb(q)
                        clusters.remove(at: b)
                        merged = true
                        break outer
                    }
                }
            }
        }
        let captions = page.lines.filter { isCaption($0.text) }
        var out: [PDFRegion] = []
        for c in clusters where c.width >= 40 && c.height >= (captions.isEmpty ? 30 : 25) {
            var x0 = c.x0, y0 = c.y0, x1 = c.x1, y1 = c.y1
            // The labels around it: lines inside, and short small ones close by.
            for _ in 0..<3 {
                var changed = false
                for line in page.lines where !isCaption(line.text) {
                    let m = center(line)
                    let inside = m.x >= x0 - 2 && m.x <= x1 + 2 && m.y >= y0 - 2 && m.y <= y1 + 2
                    let label = line.text.count <= 24 && line.size <= 1.02 * body && !".!?".contains(line.text.last ?? "x")
                    let close = label && m.x >= x0 - 1.5 * body && m.x <= x1 + 1.5 * body && m.y >= y0 - 1.5 * body && m.y <= y1 + 1.5 * body
                    guard inside || close else { continue }
                    let nx0 = min(x0, line.x), ny0 = min(y0, line.y), nx1 = max(x1, line.x + line.width), ny1 = max(y1, line.bottom)
                    if nx0 < x0 || ny0 < y0 || nx1 > x1 || ny1 > y1 { changed = true }
                    x0 = nx0; y0 = ny0; x1 = nx1; y1 = ny1
                }
                if !changed { break }
            }
            var region = PDFRegion(x: x0, y: y0, width: x1 - x0, height: y1 - y0, isTable: false)
            // Never over a caption.
            for caption in captions {
                let m = center(caption)
                guard m.x >= region.x, m.x <= region.maxX, m.y >= region.y, m.y <= region.maxY else { continue }
                if m.y > (region.y + region.maxY) / 2 { region.height = max(0, caption.y - 1 - region.y) } else { let bottom = region.maxY; region.y = caption.bottom + 1; region.height = bottom - region.y }
            }
            let confirmed = captions.contains { line in
                guard overlap(line.x, line.x + line.width, region.x, region.maxX) > 0.3 * min(line.width, region.width) else { return false }
                return (line.y >= region.maxY - 2 && line.y - region.maxY <= 4 * body) || (line.bottom <= region.y + 2 && region.y - line.bottom <= 4 * body)
            }
            let strong = c.curves >= 5 || c.marks >= 12 || c.sizes.count >= 5
            let weak = c.curves >= 1 || c.marks >= 3 || c.sizes.count >= 2 || c.boxes >= 2
            guard strong || (confirmed && weak && c.count >= 4) else { continue }
            // With no caption to vouch for it, a small ornament (a seal, a logo, a rule with a flourish) is not a picture worth a place.
            if !confirmed {
                let labels = page.lines.filter { line in
                    let m = center(line)
                    return m.x >= region.x && m.x <= region.maxX && m.y >= region.y && m.y <= region.maxY
                }.count
                guard region.width >= 90, region.height >= 60, labels >= 3 || region.width * region.height >= 15000 else { continue }
            }
            // A caption vouches for a low row of boxes.
            guard region.width >= 50, region.height >= (confirmed ? 25 : 35), region.width * region.height <= 0.7 * page.width * page.height else { continue }
            // Running prose inside is not a picture's label: this is something else.
            let prosy = page.lines.filter { line in
                let m = center(line)
                return prose(line, body: body) && m.x >= region.x && m.x <= region.maxX && m.y >= region.y && m.y <= region.maxY
            }
            guard prosy.count < 3 else { continue }
            guard !tables.contains(where: { t in
                overlap(t.x, t.maxX, region.x, region.maxX) > 0.3 * min(t.width, region.width) && overlap(t.y, t.maxY, region.y, region.maxY) > 0.3 * min(t.height, region.height)
            }) else { continue }
            // A little air, so no tick number is cut at the edge.
            let (left, top, right, bottom) = (min(4, region.x), min(3, region.y), min(4, page.width - region.maxX), min(2, page.height - region.maxY))
            let underCaption = captions.contains { $0.bottom <= region.y + 2 && region.y - $0.bottom <= 4 * body && overlap($0.x, $0.x + $0.width, region.x, region.maxX) > 0 }
            region = PDFRegion(x: region.x - left, y: region.y - top, width: region.width + left + max(right, 0), height: region.height + top + max(bottom, 0), isTable: underCaption)
            out.append(region)
        }
        return out
    }
}
