import Foundation
import Testing
@testable import ReaderCore

/// An EPUB with these pages, in reading order, and extra files.
private func epub(_ pages: [(String, String)], extra: [String: Data] = [:], nav: String? = nil) throws -> URL {
    var files: [String: Data] = extra
    files["META-INF/container.xml"] = Data(#"<container><rootfiles><rootfile full-path="OPS/a.opf"/></rootfiles></container>"#.utf8)
    let items = pages.enumerated().map { #"<item id="p\#($0.offset)" href="\#($0.element.0)" media-type="application/xhtml+xml"/>"# }.joined()
    let spine = pages.indices.map { #"<itemref idref="p\#($0)"/>"# }.joined()
    files["OPS/a.opf"] = Data("<package><metadata><dc:title>T</dc:title></metadata><manifest>\(items)\(nav == nil ? "" : #"<item id="nav" href="nav.xhtml" properties="nav"/>"#)</manifest><spine>\(spine)</spine></package>".utf8)
    if let nav { files["OPS/nav.xhtml"] = Data(nav.utf8) }
    for (name, html) in pages { files["OPS/\(name)"] = Data(html.utf8) }
    return try zip(files)
}

private func lines(_ text: String) -> [String] { text.components(separatedBy: "\n") }
private func slice(_ text: String, _ run: Run) -> String { text.slice(run.at, run.end) }

/// Offsets that are valid by construction: nothing is dropped by `validated`.
private func expectLinesUp(_ text: String, _ structure: Structure) {
    #expect(Book.clean(text) == text)
    #expect(structure.validated(for: Book(text)) == structure)
}

@Test func epubStructure() throws {
    let one = ##"""
    <html xmlns:epub="x"><head><title>skip me</title></head><body>
    <h1>Title Here</h1>
    <p>First paragraph with <em>italic</em>, <strong>bold <em>both</em></strong> and <code>code</code> and E=mc<sup>2</sup> and 10<sup>th</sup>.<sup><a epub:type="noteref" href="notes.xhtml#n1">1</a></sup> Next sentence.</p>
    <blockquote><p>Quoted line.</p><blockquote><p>Deeper.</p></blockquote></blockquote>
    <ul><li>Apple</li><li>Pear<ol start="3"><li>Three</li><li>Four</li></ol></li></ul>
    <pre>line one
      line two</pre>
    <figure><img src="img/a.png" alt="A  cat"/><figcaption>Figure 1. A cat.</figcaption></figure>
    <p>After.<span epub:type="pagebreak" id="pb1" title="12">12</span> More&nbsp;text &apos;quoted&apos; &hellip;</p>
    <svg><image xlink:href="img/b.jpg"/></svg>
    <svg><rect width="3"/></svg>
    <p>Pandoc<a href="#fn1" class="footnote-ref" role="doc-noteref"><sup>2</sup></a> note.</p>
    <section epub:type="footnotes"><h2>Notes</h2><ol><li id="fn1"><p>Pandoc body <a href="#fnref1" role="doc-backlink">↩︎</a></p></li></ol></section>
    <p>Last words.</p>
    </body></html>
    """##
    let notes = #"<html><body><aside epub:type="endnote" id="n1"><p>1. The endnote text.</p></aside></body></html>"#
    let contents = try EPUB.read(epub([("one.xhtml", one), ("notes.xhtml", notes)], extra: ["OPS/img/a.png": Data("PNG".utf8), "OPS/img/b.jpg": Data("JPG".utf8)]))
    let text = contents.text, s = contents.structure
    expectLinesUp(text, s)
    #expect(lines(text) == [
        "Title Here", "First paragraph with italic, bold both and code and E=mc2 and 10th. Next sentence.", "Quoted line.", "Deeper.",
        "Apple", "Pear", "Three", "Four", "line one", "line two", "Figure 1. A cat.", "After. More text 'quoted' …", "Pandoc note.", "Last words.",
    ])
    let book = Book(text)
    func block(_ line: String) -> Block? { book.paragraphs.first { $0.text == line }.flatMap { p in s.blocks.first { $0.at == p.start } } }
    #expect(block("Title Here")?.kind == .heading && block("Title Here")?.level == 1)
    #expect(block("Quoted line.")?.quote == 1 && block("Deeper.")?.quote == 2)
    #expect(block("Apple")?.kind == .listItem && block("Apple")?.number == nil && block("Apple")?.level == 1)
    #expect(block("Three")?.number == 3 && block("Four")?.number == 4 && block("Four")?.level == 2)
    #expect(block("line two")?.kind == .code)
    #expect(block("Figure 1. A cat.")?.kind == .caption)
    #expect(block("Last words.") == nil)
    #expect(s.runs.map { [slice(text, $0), "\($0.style.rawValue)"] } == [["italic", "1"], ["bold", "2"], ["both", "3"], ["code", "4"], ["2", "8"], ["th", "8"]])
    // The figure with its caption, the picture inside the SVG, and the notes: none of it is in the text.
    let caption = book.paragraphs.first { $0.text == "Figure 1. A cat." }!.start
    let pandoc = book.paragraphs.first { $0.text == "Pandoc note." }!.start
    #expect(s.figures.map(\.at) == [caption, pandoc])
    #expect(s.figures[0].alt == "A cat" && s.figures[0].caption == caption && s.figures[1].alt == nil)
    #expect(contents.assets.count == 2 && contents.assets[s.figures[0].asset] == Data("PNG".utf8) && contents.assets[s.figures[1].asset] == Data("JPG".utf8))
    #expect(contents.vectorImagesSkipped == 1)
    #expect(s.notes.map(\.label) == ["1", "2"] && s.notes.map(\.text) == ["The endnote text.", "Pandoc body"])
    #expect(text.slice(s.notes[0].at - 5, s.notes[0].at) == "10th." && text.slice(s.notes[1].at - 6, s.notes[1].at) == "Pandoc")
    #expect(!text.contains("endnote") && !text.contains("body") && !text.contains("12") && !text.contains("↩"))
}

@Test func epubFigureAtTheEndAndBeforeFirstText() throws {
    let contents = try EPUB.read(epub([("a.xhtml", #"<img src="c.png" alt="cover"/>"#), ("b.xhtml", "<p>Text.</p><img src='d.png'/>")],
                                      extra: ["OPS/c.png": Data("C".utf8), "OPS/d.png": Data("D".utf8)]))
    #expect(contents.text == "Text.")
    #expect(contents.structure.figures.map(\.at) == [0, 5])
    #expect(contents.structure.figures.map(\.alt) == ["cover", nil])
}

@Test func epubStartsAtBodyMatter() throws {
    let nav = ##"<nav epub:type="landmarks"><ol><li><a epub:type="frontmatter" href="a.xhtml">Front</a></li><li><a epub:type="bodymatter" href="c.xhtml#go">Body</a></li></ol></nav>"##
    let contents = try EPUB.read(epub([("a.xhtml", "<h1>Imprint</h1><p>Legal.</p>"), ("c.xhtml", #"<p>Dedication.</p><h2 id="go">Chapter</h2><p>Text.</p>"#)], nav: nav))
    let start = try #require(contents.structure.start)
    #expect(String(contents.text.dropFirst(start).prefix(7)) == "Chapter")
    #expect(contents.text.hasPrefix("Imprint\nLegal."))
}

@Test func epubStartsAfterTheGutenbergHeader() throws {
    let page = #"<header><h2>The Project Gutenberg eBook of X</h2><div><span>*** START OF THE PROJECT GUTENBERG EBOOK X ***</span></div></header><h1>X</h1><p>Text.</p>"#
    let contents = try EPUB.read(epub([("a.xhtml", page)]))
    let start = try #require(contents.structure.start)
    #expect(String(contents.text.dropFirst(start).prefix(3)) == "X\nT")
}

@Test func epubTolerantMarkup() throws {
    // Unclosed paragraphs and list items, a bare ampersand, uppercase tags, a stray less-than sign, unquoted attributes.
    let html = "<BODY><P>One &amp; two<P>Three < four & five<UL><LI>a<LI>b</UL><H3 id=x>Head<BR>line</H3><script>var a = '<p>no</p>';</script><!-- <p>gone</p> --><p>End"
    let contents = try EPUB.read(epub([("a.xhtml", html)]))
    #expect(lines(contents.text) == ["One & two", "Three < four & five", "a", "b", "Head line", "End"])
    #expect(contents.structure.blocks.map(\.kind) == [.listItem, .listItem, .heading])
    expectLinesUp(contents.text, contents.structure)
}

@Test func longParagraphsAreCutAndMarkedContinued() throws {
    let sentence = "Another sentence of the long story goes on here. "
    let html = "<p><em>" + String(repeating: sentence, count: 90) + "</em></p><ul><li>" + String(repeating: sentence, count: 60) + "</li></ul>"
    let contents = try EPUB.read(epub([("a.xhtml", html)]))
    let book = Book(contents.text)
    #expect(book.paragraphs.count > 2 && book.paragraphs.allSatisfy { $0.length <= 1500 })
    expectLinesUp(contents.text, contents.structure)
    #expect(contents.structure.blocks.filter { $0.continued }.count == book.paragraphs.count - 2)
    #expect(contents.structure.blocks.filter { $0.kind == .listItem && !$0.continued }.count == 1)
    // Every piece of the italic paragraph carries its own run, none crossing a line break.
    let italic = contents.structure.runs.filter { $0.style == .italic }
    #expect(italic.count >= 3 && italic.allSatisfy { !contents.text.slice($0.at, $0.end).contains("\n") })
}

@Test func structureValidationDropsWhatDoesNotLineUp() {
    let book = Book("Heading\nSecond line here\nThird")
    let broken = Structure(
        blocks: [Block(at: 0, kind: .heading, level: 9), Block(at: 3, kind: .heading, level: 1), Block(at: 8, quote: 1), Block(at: 8, kind: .code)],
        runs: [Run(at: 0, length: 4, style: .italic), Run(at: 2, length: 4, style: .bold), Run(at: 5, length: 9, style: .bold), Run(at: 9, length: 6, style: .code), Run(at: 100, length: 2, style: .code)],
        figures: [Figure(at: 8, asset: "a"), Figure(at: 4, asset: "b"), Figure(at: book.length, asset: "c"), Figure(at: 0, asset: "")],
        notes: [Note(at: 7, label: "1", text: "n"), Note(at: 99, label: "2", text: "n")], start: 3)
    let ok = broken.validated(for: book)
    #expect(ok.blocks.map(\.at) == [0, 8] && ok.blocks[0].level == 6 && ok.blocks[1].kind == .paragraph)
    #expect(ok.runs.map(\.at) == [0, 9])
    #expect(ok.figures.map(\.asset) == ["a", "c"])
    #expect(ok.notes.map(\.at) == [7] && ok.start == nil)
}

@Test func oldDetailsStillDecode() throws {
    let old = #"{"chapters":[{"title":"One","start":0,"level":0}],"pages":[0,1500]}"#
    let details = try JSONDecoder().decode(Details.self, from: Data(old.utf8))
    #expect(details.chapters.map(\.title) == ["One"] && details.pages == [0, 1500] && details.version == nil && details.structure == nil)
    // Missing keys, and a sidecar from another version, never blank a book.
    #expect((try? JSONDecoder().decode(Details.self, from: Data("{}".utf8))) != nil)
    let odd = try JSONDecoder().decode(Details.self, from: Data(#"{"chapters":[],"version":9,"structure":{"blocks":[{"at":1,"kind":"future"}],"runs":"bad","extra":1}}"#.utf8))
    #expect(odd.version == 9 && odd.structure?.blocks.first?.kind == .paragraph && odd.structure?.runs.isEmpty == true)
    // What this build writes reads back the same.
    let new = Details(chapters: [Chapter(title: "A", start: 0, level: 0)], pages: [], version: ParserVersion.epub,
                      structure: Structure(blocks: [Block(at: 0, kind: .heading, level: 2)], runs: [Run(at: 1, length: 2, style: [.bold, .italic])],
                                           figures: [Figure(at: 5, asset: "a.png", alt: "x", width: 3, height: 4)], notes: [Note(at: 2, label: "1", text: "n")], start: 0))
    #expect(try JSONDecoder().decode(Details.self, from: JSONEncoder().encode(new)) == new)
}

@Test func structureIndexLooksUpByPlace() {
    let book = Book("One\nTwo\nThree")
    let s = Structure(blocks: [Block(at: 4, kind: .heading, level: 1)], runs: [Run(at: 4, length: 3, style: .bold)], figures: [Figure(at: 4, asset: "a"), Figure(at: 4, asset: "b"), Figure(at: 13, asset: "c")],
                      notes: [Note(at: 3, label: "1", text: "n")]).validated(for: book)
    let index = StructureIndex(s)
    #expect(index.block(at: 4)?.kind == .heading && index.block(at: 0) == nil)
    #expect(index.runs(from: 4, to: 7).count == 1 && index.runs(from: 0, to: 3).isEmpty)
    #expect(index.figures(at: 4).map(\.asset) == ["a", "b"] && index.figures(at: 13).map(\.asset) == ["c"] && index.figures(at: 0).isEmpty)
    #expect(index.notes(from: 0, to: 3).count == 1 && index.notes(from: 4, to: 7).isEmpty)
}

// MARK: Markdown

@Test func markdownStructure() {
    let source = """
    # Title

    Intro with *italic*, **bold**, ***both***, `co de` and [a link](http://x.y) and a note.[^a]
    Wrapped line.

    > Quote one
    > > nested

    1. First
    2. Second
       - nested bullet

       Second paragraph of the item.
    3. Third

    - [ ] task

    ```swift
    let x = 1
    ```

    ![alt text](pics/a%20b.png "title")
    ![gone](https://example.com/x.png)

    Closing paragraph.

    | Lamp | Colour |
    |------|--------|
    | Port | Red |

    Setext
    ------

    [^a]: The note body with *emphasis*,
        and a second line.
    """
    let document = Markdown.parse(source) { $0 == "pics/a b.png" ? Data("PNG".utf8) : nil }
    let text = document.text, s = document.structure
    expectLinesUp(text, s)
    #expect(lines(text) == [
        "Title", "Intro with italic, bold, both, co de and a link and a note. Wrapped line.", "Quote one", "nested", "First", "Second", "nested bullet",
        "Second paragraph of the item.", "Third", "task", "let x = 1", "Closing paragraph.", "Lamp Colour", "Port Red", "Setext",
    ])
    let book = Book(text)
    func block(_ line: String) -> Block? { book.paragraphs.first { $0.text == line }.flatMap { p in s.blocks.first { $0.at == p.start } } }
    #expect(block("Title")?.level == 1 && block("Setext")?.level == 2 && block("Setext")?.kind == .heading)
    #expect(block("Quote one")?.quote == 1 && block("nested")?.quote == 2)
    #expect(block("First")?.number == 1 && block("Second")?.number == 2 && block("Third")?.number == 3 && block("nested bullet")?.level == 2 && block("nested bullet")?.number == nil)
    #expect(block("Second paragraph of the item.")?.continued == true && block("Second paragraph of the item.")?.kind == .listItem)
    #expect(block("task")?.kind == .listItem && block("task")?.level == 1 && block("let x = 1")?.kind == .code)
    #expect(s.runs.map { [slice(text, $0), "\($0.style.rawValue)"] } == [["italic", "1"], ["bold", "2"], ["both", "3"], ["co de", "4"]])
    let closing = book.paragraphs.first { $0.text == "Closing paragraph." }!.start
    #expect(s.figures.map(\.at) == [closing] && s.figures[0].alt == nil && document.assets.count == 1 && document.imagesSkipped == 1)
    #expect(!text.contains("alt text") && !text.contains("gone"))
    #expect(s.notes.map(\.label) == ["1"] && s.notes[0].text == "The note body with emphasis, and a second line.")
    #expect(text.slice(s.notes[0].at - 5, s.notes[0].at) == "note." )
    #expect(document.chapters.map(\.title) == ["Title", "Setext"] && document.chapters.map(\.level) == [0, 1])
}

// MARK: Alignment

@Test func alignmentFindsTheSamePlace() {
    let old = Book.clean((0..<400).map { "Paragraph \($0) says that the \($0 * 7) quick foxes jumped over the lazy dog number \($0 * 13)." }.joined(separator: "\n"))
    // The new text has a heading, a dropped running head, changed punctuation and an extra paragraph in front.
    var parts = old.components(separatedBy: "\n").map { $0.replacingOccurrences(of: "the lazy", with: "the “lazy”") }
    parts.insert("A new heading", at: 0)
    parts.insert("Extra front matter that never was", at: 1)
    parts.remove(at: 150)
    let new = parts.joined(separator: "\n")
    let ns = old as NSString
    for fraction in [0.1, 0.33, 0.5, 0.8, 0.97] {
        let at = ns.range(of: "quick foxes", options: [], range: NSRange(location: Int(Double(ns.length) * fraction), length: ns.length - Int(Double(ns.length) * fraction))).location
        let mapped = Alignment.map(at, from: old, to: new)
        let oldWords = Alignment.words(old.slice(at, min(at + 80, ns.length))).keys.prefix(6)
        let newWords = Alignment.words(new.slice(mapped, min(mapped + 80, new.utf16.count))).keys.prefix(6)
        #expect(Array(oldWords) == Array(newWords), "at \(fraction)")
    }
    #expect(Alignment.overlap(old, new) > 0.9 && Alignment.overlap(old, "A different book entirely, about other things. " + String(repeating: "word ", count: 50)) == 0)
    #expect(Alignment.map(0, from: old, to: new) == 0)
    #expect(Alignment.map(old.utf16.count, from: old, to: new) == new.utf16.count)
    // Nothing in common: the same fraction, at the start of a line, inside the text.
    let other = "Totally different words here\nand more of them over there"
    let far = Alignment.map(ns.length * 3 / 4, from: old, to: other)
    #expect(far == 29 && far <= other.utf16.count)
}

// MARK: Real books

/// The mission corpus, when this checkout has it.
private let corpus = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent(".agent/missions/faithful-reader/corpus")
private let hasCorpus = FileManager.default.fileExists(atPath: corpus.appendingPathComponent("se-alice.epub").path)

private func report(_ name: String, _ text: String, _ s: Structure, chapters: Int, assets: Int = 0, bytes: Int = 0, vectors: Int = 0, seconds: Duration) {
    let book = Book(text)
    let kinds = Dictionary(grouping: s.blocks, by: \.kind).mapValues(\.count)
    let start = s.start.map { "\($0) (\"\(text.slice($0, min($0 + 40, text.utf16.count)).replacingOccurrences(of: "\n", with: " ⏎ "))\")" } ?? "none"
    print("""
    [\(name)] \(text.utf16.count) chars, \(book.paragraphs.count) paragraphs, \(chapters) chapters, parsed in \(seconds)
      headings \(kinds[.heading] ?? 0) (levels \(Dictionary(grouping: s.blocks.filter { $0.kind == .heading }, by: \.level).mapValues(\.count).sorted { $0.key < $1.key })), list items \(kinds[.listItem] ?? 0), \
    quoted \(s.blocks.filter { $0.quote > 0 }.count), code \(kinds[.code] ?? 0), captions \(kinds[.caption] ?? 0), continued \(s.blocks.filter(\.continued).count), runs \(s.runs.count)
      figures \(s.figures.count), notes \(s.notes.count), assets \(assets) (\(bytes) bytes), vector images skipped \(vectors), start \(start)
    """)
}

@Test(.enabled(if: hasCorpus), arguments: ["se-alice", "gut-alice", "gut-flatland"])
func corpusEPUBs(name: String) throws {
    let clock = ContinuousClock()
    var contents: EPUB.Contents?
    let took = try clock.measure { contents = try EPUB.read(corpus.appendingPathComponent("\(name).epub")) }
    let c = try #require(contents), s = c.structure, book = Book(c.text)
    report(name, c.text, s, chapters: c.chapters.count, assets: c.assets.count, bytes: c.assets.values.reduce(0) { $0 + $1.count }, vectors: c.vectorImagesSkipped, seconds: took)
    // Offsets: the text is clean, and every entry of the sidecar lines up with it.
    #expect(Book.clean(c.text) == c.text)
    #expect(s.validated(for: book) == s)
    #expect(s.blocks.allSatisfy { b in book.paragraphs.contains { $0.start == b.at } })
    // Chapter starts land on the paragraph they name.
    for chapter in c.chapters { #expect(book.paragraphs.contains { $0.start == chapter.start } || chapter.start == book.length) }
    #expect(s.figures.allSatisfy { c.assets[$0.asset] != nil })
    func paragraph(at offset: Int) -> String { book.paragraphs[book.paragraph(at: offset)].text }
    switch name {
    case "se-alice":
        let chapterOne = try #require(book.paragraphs.first { $0.text == "Down the Rabbit-Hole" })
        let block = try #require(s.blocks.first { $0.at == chapterOne.start })
        #expect(block.kind == .heading)
        let ordinal = book.paragraphs[book.paragraph(at: chapterOne.start - 1)]
        #expect(ordinal.text == "I" && s.blocks.first { $0.at == ordinal.start }?.kind == .heading)
        print("  SE Alice chapter I: heading level \(block.level) \"\(chapterOne.text)\", the paragraph before it is \"\(book.paragraphs[book.paragraph(at: chapterOne.start - 1)].text)\"")
        let rabbit = try #require(s.figures.first { $0.alt?.hasPrefix("A white rabbit wearing a waistcoat") == true })
        let before = book.paragraphs[book.paragraph(at: rabbit.at) - 1].text, after = paragraph(at: rabbit.at)
        print("  White Rabbit figure \(rabbit.asset) at \(rabbit.at): after \"…\(before.suffix(30))\", before \"\(after.prefix(30))…\"")
        #expect(before.hasSuffix("rabbit-hole under the hedge.") && after.hasPrefix("In another moment"))
        #expect(s.figures.count >= 40)
        #expect(s.start != nil)
    case "gut-alice":
        #expect(paragraph(at: try #require(s.start)) == "Alice’s Adventures in Wonderland")
    default:
        #expect(s.figures.count >= 12)
        #expect(s.runs.contains { $0.style.contains(.superscript) })
        #expect(s.start != nil)
    }
}

@Test(.enabled(if: hasCorpus)) func corpusMarkdown() throws {
    let clock = ContinuousClock()
    var document: Markdown.Document?
    let took = clock.measure { document = Markdown.parse((try? String(contentsOf: corpus.appendingPathComponent("sample.md"), encoding: .utf8)) ?? "") }
    let d = try #require(document), s = d.structure
    report("sample.md", d.text, s, chapters: d.chapters.count, seconds: took)
    print(d.text.components(separatedBy: "\n").map { "    " + $0 }.joined(separator: "\n"))
    #expect(Book.clean(d.text) == d.text && s.validated(for: Book(d.text)) == s)
    #expect(!d.text.contains("lighthouse at dusk"))
    #expect(s.blocks.filter { $0.kind == .heading }.map(\.level) == [1, 2, 3, 2, 3])
    #expect(s.notes.count == 1 && s.notes[0].text == "The footnote text sits here.")
}

/// Old text against new: the Gutenberg and the Standard Ebooks Alice are different files of one book, so
/// the same place in one is a place in the other, with different typography, front matter and line breaks.
@Test(.enabled(if: hasCorpus)) func alignmentOnRealText() throws {
    let gut = try EPUB.read(corpus.appendingPathComponent("gut-alice.epub")).text
    let se = try EPUB.read(corpus.appendingPathComponent("se-alice.epub")).text
    let ns = gut as NSString
    var good = 0, total = 0
    let clock = ContinuousClock()
    var worst = Duration.zero
    for tenth in 1...17 {
        // A word in the middle of a line, a tenth of the way through the text further on each time.
        let guess = ns.length * tenth / 20
        let at = (ns.range(of: " ", options: [], range: NSRange(location: guess, length: 100)).upperBound)
        var mapped = 0
        worst = max(worst, clock.measure { mapped = Alignment.map(at, from: gut, to: se) })
        let a = Alignment.words(gut.slice(at, min(at + 120, ns.length))).keys.prefix(8)
        let b = Alignment.words(se.slice(mapped, min(mapped + 120, se.utf16.count))).keys.prefix(8)
        total += 1
        if Array(a) == Array(b) { good += 1 } else { print("  no match at \(tenth)/20: \"\(gut.slice(at, at + 50))\" → \"\(se.slice(mapped, mapped + 50))\"") }
    }
    print("  overlap gut-alice → se-alice: \(Alignment.overlap(gut, se)), gut-alice → flatland: \(Alignment.overlap(gut, try EPUB.read(corpus.appendingPathComponent("gut-flatland.epub")).text))")
    print("  alignment gut-alice → se-alice: \(good) of \(total) places land on the same words, slowest \(worst)")
    #expect(good >= total - 2)
}

// MARK: - Upgrades and note markers

@Test func aNoteMarkerThatOpensAParagraphSitsAtTheEndOfTheParagraphBefore() throws {
    let html = #"<html><body><p>Text of the first paragraph.</p><p><sup><a epub:type="noteref" href="n.xhtml#n1">1</a></sup></p><p>Second paragraph.</p></body></html>"#
    let notes = #"<html><body><aside epub:type="endnote" id="n1"><p>1. The note.</p></aside></body></html>"#
    let contents = try EPUB.read(epub([("one.xhtml", html), ("n.xhtml", notes)]))
    let book = Book(contents.text)
    let note = try #require(contents.structure.notes.first)
    let first = book.paragraphs[0]
    // `at` is the end of the word the marker follows, so a view that draws it at `at - start - 1` finds a letter.
    #expect(note.at == first.end && note.at - first.start > 0)
    #expect(StructureIndex(contents.structure).notes(from: first.start, to: first.end).count == 1)
    #expect(StructureIndex(contents.structure).notes(from: book.paragraphs[1].start, to: book.paragraphs[1].end).isEmpty)
}

@Test func upgradeKeepsAPlaceNotStartedAndMapsOthers() {
    let old = "Front matter here.\nChapter one begins now with some words.\nThe second paragraph is here to read."
    let new = "Chapter one begins now with some words.\nThe second paragraph is here to read."
    #expect(Upgrade.position(0, from: old, to: new) == 0)
    let place = (old as NSString).range(of: "second").location
    #expect(Upgrade.position(place, from: old, to: new) == (new as NSString).range(of: "second").location)
    #expect(Upgrade.position(10_000, from: old, to: new) == new.utf16.count)
}

@Test func aReadThatCannotReachMarkdownPicturesKeepsTheOldBook() {
    let with = Structure(figures: [Figure(at: 0, asset: "001-a.png", alt: nil, width: 1, height: 1)])
    #expect(Upgrade.losesPictures(old: with, new: Structure(), fileType: "md"))
    #expect(Upgrade.losesPictures(old: with, new: nil, fileType: "markdown"))
    #expect(!Upgrade.losesPictures(old: with, new: with, fileType: "md"))
    #expect(!Upgrade.losesPictures(old: Structure(), new: Structure(), fileType: "md"))
    // An EPUB or a PDF carries its pictures: a read that finds fewer is a better read.
    #expect(!Upgrade.losesPictures(old: with, new: Structure(), fileType: "epub"))
    #expect(!Upgrade.losesPictures(old: with, new: Structure(), fileType: "pdf"))
}

@Test func triedVersionIsKeptAndOldDetailsStillDecode() throws {
    let tried = Details(version: 2, triedVersion: 4)
    #expect(try JSONDecoder().decode(Details.self, from: JSONEncoder().encode(tried)).triedVersion == 4)
    #expect(try JSONDecoder().decode(Details.self, from: Data(#"{"chapters":[],"pages":[],"version":2}"#.utf8)).triedVersion == nil)
}
