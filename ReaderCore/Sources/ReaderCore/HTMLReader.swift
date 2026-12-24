import Foundation

/// Turns the pages of an EPUB into the spoken string and its `Structure`, in one pass over a tolerant tokenizer.
/// Headings, lists, quotes, code, captions, emphasis, images and notes come from the markup; what is not spoken
/// (note markers and bodies, page-break markers, alt text, list markers) never enters the string.
final class HTMLReader {
    var builder = StructureBuilder()
    /// Image files by asset name; the figures in `builder` point to them.
    var assets: [String: Data] { store.files }
    /// Vector-only SVG images and `.svg` files: they have no pixels the app can store, so they are left out.
    private(set) var vectorImagesSkipped = 0
    /// The offset where each wanted `path#id` lands.
    private(set) var anchors: [String: Int] = [:]

    private let wanted: Set<String>
    private let noteTargets: Set<String>
    private let resolve: (_ href: String, _ page: String) -> String
    private let loadImage: (String) -> Data?
    private var store = AssetStore()

    init(wanted: Set<String>, noteTargets: Set<String>, resolve: @escaping (String, String) -> String, loadImage: @escaping (String) -> Data?) {
        self.wanted = wanted
        self.noteTargets = noteTargets
        self.resolve = resolve
        self.loadImage = loadImage
    }

    // MARK: Element tables

    private static let blocks: Set<String> = [
        "address", "article", "aside", "blockquote", "body", "caption", "center", "dd", "details", "div", "dl", "dt", "fieldset",
        "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hgroup", "hr", "html", "li", "main",
        "nav", "ol", "p", "pre", "section", "summary", "table", "tbody", "tfoot", "thead", "tr", "ul",
    ]
    private static let voids: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "image", "input", "link", "meta", "source", "track", "wbr"]
    private static let skipped: Set<String> = ["head", "script", "style", "title", "math", "template", "noscript", "object", "audio", "video", "canvas", "select", "button"]
    private static let noteTypes: Set<String> = ["footnote", "endnote", "rearnote"]
    private static let noteRoles: Set<String> = ["doc-footnote", "doc-endnote"]
    private static let containerTypes: Set<String> = ["footnotes", "endnotes", "rearnotes"]
    private static let containerRoles: Set<String> = ["doc-footnotes", "doc-endnotes"]

    private struct Frame {
        var name: String
        var style: Run.Style = []
        var heading = 0
        var pre = false
        var caption = false
        var quote = false
        var item = false
        /// A list: `counter` is the last number given.
        var list = false
        var ordered = false
        var counter = 0
        var skip = false
        var svg = false
        var svgImages = 0
        var container = false
        var drop = false
        /// A note reference: its key, the label is read from its text.
        var marker: String?
        var capturesNote = false
        var figure = false
        var figureImages: [Int] = []
        var captionBase = 0
    }

    private var frames: [Frame] = []
    private var skipDepth = 0, svgDepth = 0, containerDepth = 0, dropDepth = 0, markerDepth = 0
    private var markerLabel = ""
    private var capture: (key: String?, frame: Int)?
    private var noteBuffer = ""
    private var page = ""
    private var imagesInSVG = 0

    // MARK: Reading

    /// The keys (`path#id`) of the links that point at notes, in these tokens.
    static func noteTargets(_ tokens: [HTMLToken], page: String, resolve: (String, String) -> String) -> Set<String> {
        var out = Set<String>(), sup = 0
        for (i, token) in tokens.enumerated() {
            switch token {
            case .start("sup", _, let selfClosing): if !selfClosing { sup += 1 }
            case .end("sup"): sup = max(sup - 1, 0)
            case .start("a", let attributes, _):
                if let key = noteKey(tokens, at: i, attributes: attributes, page: page, inSup: sup > 0, resolve: resolve) { out.insert(key) }
            default: break
            }
        }
        return out
    }

    /// Reads one page. Call in reading order; `builder` accumulates the book.
    func read(_ tokens: [HTMLToken], page: String) {
        self.page = page
        builder.flush()
        frames = []
        skipDepth = 0; svgDepth = 0; containerDepth = 0; dropDepth = 0; markerDepth = 0
        capture = nil
        for (i, token) in tokens.enumerated() {
            switch token {
            case .text(let s): text(s)
            case .start(let name, let attributes, let selfClosing): start(name, attributes, selfClosing: selfClosing, tokens: tokens, index: i)
            case .end(let name): end(name)
            }
        }
        while !frames.isEmpty { pop() }
        builder.flush()
    }

    // MARK: Text

    private func text(_ s: String) {
        if skipDepth > 0 || svgDepth > 0 || dropDepth > 0 { return }
        if markerDepth > 0 { markerLabel += s; return }
        if capture != nil { noteBuffer += s.replacing(#"\s+"#, with: " "); return }
        if containerDepth > 0 { return }
        if frames.contains(where: \.pre) {
            let lines = s.components(separatedBy: "\n")
            for (k, line) in lines.enumerated() {
                if k > 0 { builder.flush() }
                builder.add(line)
            }
        } else {
            builder.add(s)
        }
    }

    // MARK: Tags

    private func start(_ name: String, _ attributes: [String: String], selfClosing: Bool, tokens: [HTMLToken], index: Int) {
        let isVoid = Self.voids.contains(name) || selfClosing
        if skipDepth > 0 {
            if !isVoid { push(Frame(name: name, skip: true)) }
            return
        }
        if svgDepth > 0, name != "image" {
            if !isVoid { push(Frame(name: name, svg: name == "svg")) }
            return
        }
        impliedEnds(before: name)
        if Self.blocks.contains(name) { boundary() }
        if let id = attributes["id"] ?? (name == "a" ? attributes["name"] : nil) {
            let key = page + "#" + (id.removingPercentEncoding ?? id)
            if wanted.contains(key), anchors[key] == nil { anchors[key] = builder.anchorOffset }
        }

        let types = Set((attributes["epub:type"] ?? "").split(whereSeparator: \.isWhitespace).map(String.init))
        let role = attributes["role"] ?? ""
        var frame = Frame(name: name)

        if Self.skipped.contains(name) || types.contains("pagebreak") || role == "doc-pagebreak" {
            frame.skip = true
            if !isVoid { push(frame) }
            return
        }
        if name == "a", isBacklink(attributes, types, role) {
            frame.drop = true
            push(frame)
            return
        }

        // Notes: their text leaves the page.
        if capture == nil {
            let key = attributes["id"].map { page + "#" + ($0.removingPercentEncoding ?? $0) }
            let explicit = !types.isDisjoint(with: Self.noteTypes) || Self.noteRoles.contains(role)
            let targeted = key.map(noteTargets.contains) ?? false
            if !types.isDisjoint(with: Self.containerTypes) || Self.containerRoles.contains(role) { frame.container = true }
            if explicit || (targeted && !["a", "span"].contains(name)) || (containerDepth > 0 && ["li", "aside", "dd", "p"].contains(name)) {
                frame.capturesNote = true
                capture = (key, frames.count)
                noteBuffer = ""
            } else if targeted, !builder.isOpen, let outer = frames.lastIndex(where: { Self.blocks.contains($0.name) }) {
                // An empty anchor at the start of a paragraph: the paragraph is the note.
                frames[outer].capturesNote = true
                capture = (key, outer)
                noteBuffer = ""
            }
        }

        switch name {
        case "br":
            if capture != nil { noteBuffer += "\n" } else if markerDepth == 0, containerDepth == 0 {
                if builder.context.kind == .heading { builder.add(" ") } else { builder.flush() }
            }
            return
        case "hr":
            return
        case "img":
            image(attributes["src"], alt: attributes["alt"])
            return
        case "image":
            image(attributes["href"] ?? attributes["xlink:href"], alt: nil)
            return
        case "svg":
            frame.svg = true
            frame.svgImages = imagesInSVG
            if !isVoid { push(frame) }
            return
        case "h1", "h2", "h3", "h4", "h5", "h6": frame.heading = Int(name.dropFirst()) ?? 2
        case "hgroup": frame.heading = 0
        case "p" where frames.last?.name == "hgroup": frame.heading = Self.hgroupLevel(tokens, from: index)
        case "pre": frame.pre = true
        case "figcaption", "caption": frame.caption = true
        case "blockquote": frame.quote = true
        case "figure":
            frame.figure = true
            frame.captionBase = builder.captionCount
        case "ul", "ol":
            frame.list = true
            frame.ordered = name == "ol"
            frame.counter = (Int(attributes["start"] ?? "") ?? 1) - 1
        case "li":
            frame.item = true
            if let list = frames.lastIndex(where: \.list) {
                if let value = Int(attributes["value"] ?? "") { frames[list].counter = value } else { frames[list].counter += 1 }
                builder.freshItem = true
                builder.itemNumber = frames[list].ordered ? frames[list].counter : nil
            } else {
                builder.freshItem = true
                builder.itemNumber = nil
            }
        case "em", "i", "cite", "dfn", "var": frame.style = .italic
        case "strong", "b": frame.style = .bold
        case "code", "kbd", "samp", "tt": frame.style = .code
        case "sub": frame.style = .subscript
        case "sup": frame = superscript(frame, tokens: tokens, index: index)
        case "a":
            if capture == nil, containerDepth == 0, let key = Self.noteKey(tokens, at: index, attributes: attributes, page: page, inSup: frames.contains { $0.name == "sup" }, resolve: resolve) {
                frame.marker = key
                markerLabel = ""
            }
        case "span", "div":
            let css = (attributes["style"] ?? "").lowercased().replacingOccurrences(of: " ", with: "")
            if css.contains("font-style:italic") || css.contains("font-style:oblique") { frame.style.insert(.italic) }
            if css.contains("font-weight:bold") || css.contains("font-weight:700") || css.contains("font-weight:800") { frame.style.insert(.bold) }
        default: break
        }
        if !isVoid { push(frame) } else if Self.blocks.contains(name) { boundary() }
    }

    private func end(_ name: String) {
        guard let index = frames.lastIndex(where: { $0.name == name }) else {
            if Self.blocks.contains(name), skipDepth == 0 { boundary() }
            return
        }
        // Frames above it were never closed: they close with it.
        while frames.count > index { pop() }
    }

    /// An open `p`, `li`, `dt`, `dd`, `tr` or cell that the next tag closes.
    private func impliedEnds(before name: String) {
        func close(_ names: Set<String>, stopAt stops: Set<String>) {
            for i in frames.indices.reversed() {
                if names.contains(frames[i].name) { while frames.count > i { pop() }; return }
                if stops.contains(frames[i].name) { return }
            }
        }
        switch name {
        case "li": close(["li"], stopAt: ["ul", "ol"])
        case "dt", "dd": close(["dt", "dd"], stopAt: ["dl"])
        case "tr": close(["tr"], stopAt: ["table"])
        case "td", "th": close(["td", "th"], stopAt: ["tr", "table"])
        default:
            if Self.blocks.contains(name), name != "li", frames.last?.name == "p" { pop() }
        }
    }

    private func push(_ frame: Frame) {
        frames.append(frame)
        if frame.skip { skipDepth += 1 }
        if frame.svg { svgDepth += 1; imagesInSVG = frame.svgImages }
        if frame.container { containerDepth += 1 }
        if frame.drop { dropDepth += 1 }
        if frame.marker != nil { markerDepth += 1 }
        refresh()
    }

    private func pop() {
        let frame = frames.removeLast()
        if frame.skip { skipDepth -= 1 }
        if frame.svg {
            svgDepth -= 1
            if imagesInSVG == frame.svgImages, svgDepth == 0 { vectorImagesSkipped += 1 }
        }
        if frame.container { containerDepth -= 1 }
        if frame.drop { dropDepth -= 1 }
        if let key = frame.marker {
            markerDepth -= 1
            let label = markerLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            if capture == nil { builder.addNoteReference(label: label.isEmpty ? "•" : label, key: key) }
            markerLabel = ""
        }
        if frame.capturesNote, let current = capture, current.frame == frames.count {
            if let key = current.key { builder.setNote(body: Book.clean(noteBuffer), for: key) }
            capture = nil
            noteBuffer = ""
        }
        if frame.figure, builder.captionCount > frame.captionBase, let caption = builder.captionStart {
            for index in frame.figureImages { builder.setCaption(of: index, to: caption) }
        }
        if Self.blocks.contains(frame.name) { boundary() }
        if frame.name == "td" || frame.name == "th" { text(" ") }
        refresh()
    }

    /// A block starts or ends: a new paragraph for the page, a line break in a note.
    private func boundary() {
        if capture != nil { noteBuffer += "\n" } else { builder.flush() }
    }

    /// Style and paragraph context follow the open elements.
    private func refresh() {
        var style: Run.Style = []
        var quote = 0
        for frame in frames { style.formUnion(frame.style); if frame.quote { quote += 1 } }
        builder.style = style
        var context = StructureBuilder.Context(quote: quote)
        if let heading = frames.last(where: { $0.heading > 0 }) {
            context.kind = .heading
            context.level = heading.heading
        } else if frames.contains(where: \.pre) {
            context.kind = .code
        } else if frames.contains(where: \.caption) {
            context.kind = .caption
        } else if frames.contains(where: \.item) {
            context.kind = .listItem
            context.level = max(frames.filter(\.list).count, 1)
        }
        builder.context = context
    }

    // MARK: Images

    private func image(_ source: String?, alt: String?) {
        guard capture == nil, containerDepth == 0, markerDepth == 0, dropDepth == 0, let source, !source.isEmpty else { return }
        if svgDepth > 0 { imagesInSVG += 1 }
        guard let name = asset(source) else { return }
        let description = alt.map { Book.clean($0).replacingOccurrences(of: "\n", with: " ") }.flatMap { $0.isEmpty ? nil : $0 }
        let index = builder.addFigure(asset: name, alt: description)
        if let figure = frames.lastIndex(where: \.figure) { frames[figure].figureImages.append(index) }
    }

    private func asset(_ source: String) -> String? {
        if source.hasPrefix("data:") {
            if source.hasPrefix("data:image/svg") { vectorImagesSkipped += 1; return nil }
            return store.inline(source)
        }
        let path = resolve(source.components(separatedBy: "#")[0], page)
        if let known = store.name(ofPath: path) { return known }
        if path.lowercased().hasSuffix(".svg") { vectorImagesSkipped += 1; return nil }
        guard let data = loadImage(path), !data.isEmpty else { return nil }
        return store.add(data, path: path)
    }

    // MARK: Notes

    private func isBacklink(_ attributes: [String: String], _ types: Set<String>, _ role: String) -> Bool {
        types.contains("backlink") || role == "doc-backlink" || (attributes["class"] ?? "").lowercased().contains("backlink")
    }

    /// An `<hgroup>` holds a title as several lines; each line is a heading of the level of the `h1`–`h6` in it.
    private static func hgroupLevel(_ tokens: [HTMLToken], from index: Int) -> Int {
        var from = index
        while from > 0 {
            if case .start("hgroup", _, _) = tokens[from] { break }
            from -= 1
        }
        for token in tokens[from...] {
            if case .end("hgroup") = token { break }
            if case .start(let name, _, _) = token, name.count == 2, name.first == "h", let n = Int(name.dropFirst()), (1...6).contains(n) { return n }
        }
        return 2
    }

    /// A marker at its sup: real text (an exponent, "4th") or a marker without a target, which is dropped.
    private func superscript(_ frame: Frame, tokens: [HTMLToken], index: Int) -> Frame {
        var out = frame
        var label = "", hasLink = false
        for token in tokens[(index + 1)...] {
            if case .end("sup") = token { break }
            if case .start("a", let attributes, _) = token, attributes["href"]?.contains("#") == true { hasLink = true }
            if case .text(let s) = token { label += s }
        }
        label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if hasLink || capture != nil { return out }
        let symbols = !label.isEmpty && label.allSatisfy { "*†‡§¶".contains($0) }
        let afterPunctuation = builder.lastCharacter.map { ".,;:!?”’\"'".contains($0) } ?? false
        if symbols || (afterPunctuation && Self.isMarkerLabel(label)) { out.drop = true } else { out.style = .superscript }
        return out
    }

    static func isMarkerLabel(_ label: String) -> Bool {
        var s = Substring(label.trimmingCharacters(in: .whitespacesAndNewlines))
        if let first = s.first, let last = s.last, "[(".contains(first), "])".contains(last), s.count > 2 { s = s.dropFirst().dropLast() }
        guard !s.isEmpty, s.count <= 4 else { return false }
        return s.allSatisfy(\.isNumber) || s.allSatisfy { "*†‡§¶#".contains($0) }
    }

    /// The `path#id` a link points at when it is a note reference: by `epub:type`/`role`, or a link in a `<sup>`
    /// (or around one) whose text is a number or a symbol. Nil for other links.
    static func noteKey(_ tokens: [HTMLToken], at index: Int, attributes: [String: String], page: String, inSup: Bool, resolve: (String, String) -> String) -> String? {
        guard let href = attributes["href"], let hash = href.firstIndex(of: "#") else { return nil }
        let file = String(href[..<hash]), fragment = String(href[href.index(after: hash)...])
        guard !fragment.isEmpty, !file.contains(":") else { return nil }
        let key = (file.isEmpty ? page : resolve(file, page)) + "#" + (fragment.removingPercentEncoding ?? fragment)
        let types = (attributes["epub:type"] ?? "").split(whereSeparator: \.isWhitespace)
        if types.contains("noteref") || attributes["role"] == "doc-noteref" { return key }
        var label = "", sup = inSup
        for token in tokens[(index + 1)...] {
            switch token {
            case .end("a"), .start("a", _, _): return sup && isMarkerLabel(label) ? key : nil
            case .start("sup", _, _): sup = true
            case .text(let s): label += s
            default: break
            }
            if label.count > 12 { return nil }
        }
        return sup && isMarkerLabel(label) ? key : nil
    }
}
