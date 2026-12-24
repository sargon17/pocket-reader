import Foundation
import Testing
import ZIPFoundation
@testable import ReaderCore

let body = Book.clean("CHAPTER I\r\n\r\nMr. Hall stayed in. It was cold!  “Why?” he said.\n\nA state-of-the-art plan — nothing more. 🙂 Yes.")
let book = Book(body)

@Test func tokensKeepTheirPlace() {
    for p in book.paragraphs {
        for t in Words.tokens(p.text, from: p.start) { #expect(body.slice(t.offset, t.offset + t.length) == t.text) }
    }
    #expect(Words.tokens("a state-of-the-art plan — yes").map(\.text) == ["a", "state-", "of-the-", "art", "plan —", "yes"])
    #expect(Words.tokens("one—two").map(\.text) == ["one—", "two"])
}

@Test func focusLetterMatchesTheMacApp() {
    #expect(["a", "word", "reader", "“Reader”", "understanding", "—"].map(Words.focusIndex) == [0, 1, 2, 3, 3, 0])
}

@Test func sentencesIgnoreAbbreviations() {
    #expect(Sentences.starts("Mr. Hall stayed in. It was cold! “Why?” he said.") == [0, 20, 33])
    #expect(Sentences.starts("He met J. Smith vs. Jones.") == [0])
}

@Test(arguments: [20, 25, 40, 400]) func chunksCoverTheTextOnce(limit: Int) {
    var at = 0, joined: [String] = []
    while let c = book.chunk(from: at, limit: limit) {
        #expect(c.text.utf16.count <= limit && !c.text.isEmpty && c.end > at)
        #expect(body.slice(c.start, c.start + c.text.utf16.count).replacingOccurrences(of: "\n", with: " ") == c.text)
        joined.append(c.text)
        at = c.end
        if joined.count > 99 { break }
    }
    #expect(joined.joined(separator: " ") == body.replacingOccurrences(of: "\n", with: " "))
}

@Test func aHeadingStandsAlone() { #expect(book.chunk(from: 0, limit: 400)?.text == "CHAPTER I") }

@Test func backAndForwardOneSentence() {
    func at(_ s: String) -> Int { (body as NSString).range(of: s).location }
    #expect(book.sentence(before: at("“Why")) == at("It was"))
    #expect(book.sentence(before: at("Mr.")) == 0)
    #expect(book.sentence(before: 0) == 0)
    #expect(book.sentence(after: at("Mr.")) == at("It was"))
    #expect(book.sentence(after: book.length - 1) == book.length)
    var back = book.length
    for _ in 0..<12 { back = book.sentence(before: back) }
    #expect(back == 0)
    var forward = 0
    for _ in 0..<12 { forward = book.sentence(after: forward) }
    #expect(forward == book.length)
}

@Test func silencesPinTheWordsAfterThem() {
    let words = Words.tokens("Yes, we did. Then we went home.")
    let starts = WordTimes.starts(words, duration: 4, pauses: [Span(0, 0.2), Span(0.6, 0.9), Span(1.5, 2.2), Span(3.8, 4)])
    #expect(starts[0] == 0.2 && starts[1] == 0.9 && starts[3] == 2.2)
    #expect(zip(starts, starts.dropFirst()).allSatisfy(<))
    #expect(WordTimes.starts(words, duration: 4, pauses: []).count == words.count)
}

@Test func pdfLinesBecomeParagraphs() {
    let full = "This is a line of text that is about as long as a full line is"
    func page(_ n: Int, _ lines: String...) -> String { (["THE BOOK"] + lines + ["\(n)"]).joined(separator: "\n") }
    let (text, starts) = PDFText.read(pages: [
        page(1, "Chapter\u{ad} One", full, "\(full) and con-", "tinues here.", full, "until the page ends with no"),
        page(2, "full stop.", "The end of a well-known, very well-", "known line."),
        page(3, "\(full).")
    ])
    #expect(!text.contains("THE BOOK"))
    #expect(text.contains("and continues here.") && text.contains("with no full stop.") && text.contains("very well-known line."))
    #expect(text.hasPrefix("Chapter One\n"))
    #expect(starts.map { String(text.dropFirst($0).prefix(9)) } == ["Chapter O", "full stop", "This is a"])
    let book = Book(text)
    let chapters = PDFText.chapters([("1. Chapter One", 0, 0), ("The end", 1, 3), ("Nowhere", 9, 0)], starts: starts, in: book)
    #expect(chapters.map { String(text.dropFirst($0.start).prefix(7)) } == ["Chapter", "The end"] && chapters[1].level == 1)
    let pages = Pages(starts: starts, textLength: book.length)
    #expect(pages.count == 3 && pages.number(at: 0) == 1 && pages.number(at: starts[1]) == 2 && pages.number(at: book.length) == 3)
}

@Test func pdfChaptersWithNumbers() {
    // The first heading is joined to the text before it, and a paragraph begins with the title of the second.
    let text = "The first page ends here. 1 Introduction\nWords about it.\nAttention is a mechanism. 2.1 Attention\nMore words about it."
    let second = (text as NSString).range(of: "1 Intro").location
    let chapters = PDFText.chapters([("Introduction", 1, 0), ("Attention", 1, 1), ("Not in the text", 1, 1)], starts: [0, second], in: Book(text))
    #expect(chapters.map { String(text.dropFirst($0.start).prefix(7)) } == ["1 Intro", "2.1 Att", "1 Intro"])
}

@Test func epubInReadingOrder() throws {
    let files = [
        "META-INF/container.xml": #"<container><rootfiles><rootfile full-path="OPS/a.opf" media-type="x"/></rootfiles></container>"#,
        "OPS/a.opf": #"""
        <package><metadata><dc:title>Caf&#233; &amp; Co</dc:title><dc:creator id="c">A. Writer</dc:creator></metadata>
        <manifest><item id="n" href="nav.xhtml" properties="nav"/><item href="t/two.xhtml" id="b"/><item id='a' href='t/one%20a.xhtml'/></manifest>
        <spine><itemref idref="n"/><itemref idref="a"/><itemref idref="b"/></spine></package>
        """#,
        "OPS/nav.xhtml": "<p>Contents</p>",
        "OPS/t/one a.xhtml": ##"<html><head><title>no</title></head><body><h1>One</h1><p>First<sup><a href="#n">1</a></sup> line<br/>and&nbsp;more &mdash; R&D.</p></body></html>"##,
        "OPS/t/two.xhtml": "<p>Second <i>part</i>.</p>"
    ]
    let contents = try EPUB.read(zip(files))
    #expect(contents.title == "Café & Co")
    #expect(contents.author == "A. Writer")
    #expect(Book.clean(contents.text) == "One\nFirst line\nand more — R&D.\nSecond part.")
    #expect(throws: ImportError.protected) {
        var locked = files
        locked["META-INF/encryption.xml"] = #"<x><CipherReference URI="OPS/t/two.xhtml"/></x>"#
        return try EPUB.read(zip(locked))
    }
    let junk = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).epub")
    try Data([1, 2, 3]).write(to: junk)
    #expect(throws: ImportError.damaged) { try EPUB.read(junk) }
}

@Test(arguments: [true, false]) func epubChaptersAndCover(hasNav: Bool) throws {
    var files = [
        "META-INF/container.xml": #"<container><rootfiles><rootfile full-path="OPS/a.opf"/></rootfiles></container>"#,
        "OPS/a.opf": #"""
        <package><metadata><meta name="cover" content="pic"/></metadata><manifest>
        <item id="x" href="toc.ncx" media-type="application/x-dtbncx+xml"/><item id="pic" href="img/front.jpg" media-type="image/jpeg"/>
        \#(hasNav ? #"<item id="n" href="nav/nav.xhtml" properties="nav" media-type="application/xhtml+xml"/>"# : "")
        <item id="a" href="one.xhtml"/><item id="b" href="two.xhtml"/></manifest><spine><itemref idref="a"/><itemref idref="b"/></spine></package>
        """#,
        "OPS/img/front.jpg": "JPEG",
        "OPS/toc.ncx": ##"""
        <ncx><docTitle><text>Book</text></docTitle><navMap><navPoint id="1"><navLabel><text>Part &amp; One</text></navLabel><content src="one.xhtml"/>
        <navPoint id="2"><navLabel><text>Inside</text></navLabel><content src="one.xhtml#in"/></navPoint></navPoint>
        <navPoint id="3"><navLabel><text>Two</text></navLabel><content src="two.xhtml#t"/></navPoint>
        <navPoint id="4"><navLabel><text>Gone</text></navLabel><content src="gone.xhtml"/></navPoint></navMap></ncx>
        """##,
        "OPS/one.xhtml": "<h1>Part</h1><p>Some text <b>here</b></p><a id='in'></a><h2>Inside</h2><p>More.</p>",
        "OPS/two.xhtml": #"<p>Before.</p><div><h1 class="c" id="t"> Two</h1></div><p>End.</p>"#
    ]
    if hasNav {
        files["OPS/nav/nav.xhtml"] = ##"""
        <nav epub:type="toc"><ol><li><a href="../one.xhtml">Part &amp; <i>One</i></a><ol><li><a href="../one.xhtml#in">Inside</a></li></ol></li>
        <li><a href="../two.xhtml#t">Two</a></li></ol></nav><nav epub:type="landmarks"><ol><li><a href="../one.xhtml">Start</a></li></ol></nav>
        """##
    }
    let contents = try EPUB.read(zip(files))
    #expect(contents.text == "Part\nSome text here\nInside\nMore.\nBefore.\nTwo\nEnd.")
    #expect(contents.chapters.map(\.title) == ["Part & One", "Inside", "Two"])
    #expect(contents.chapters.map(\.level) == [0, 1, 0])
    #expect(contents.chapters.map { String(contents.text.dropFirst($0.start).prefix(3)) } == ["Par", "Ins", "Two"])
    #expect(contents.cover == Data("JPEG".utf8))
}

@Test func sentenceAtAPlace() {
    let at = (body as NSString).range(of: "was cold").location, range = book.sentence(at: at)
    #expect(body.slice(range.lowerBound, range.upperBound) == "It was cold! ")
    #expect(book.sentence(at: 0) == 0..<9)
    #expect(Pages(starts: [], textLength: 3001).count == 3 && Pages(starts: [], textLength: 3001).number(at: 3001) == 3)
}

func zip(_ files: [String: String]) throws -> URL { try zip(files.mapValues { Data($0.utf8) }) }

func zip(_ files: [String: Data]) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).epub")
    let archive = try Archive(url: url, accessMode: .create, pathEncoding: nil)
    for (name, data) in files {
        try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) { at, size in
            data.subdata(in: Int(at)..<Int(at) + size)
        }
    }
    return url
}

@Test func markdownLosesItsMarks() {
    #expect(Markdown.text("# Title\n\nSome **bold** and\n_wrapped_ [link](http://x.y).\n\n- one\n- `two`\n\n---\nsnake_case_name")
        == "Title\nSome bold and wrapped link.\none\ntwo\nsnake_case_name")
}

@Test func markdownHeadingsAreChapters() {
    let (text, chapters) = Markdown.read("Intro\n\n## One\ntext\n\n### Deep *er*\n- item\n\n## Two\nend")
    #expect(chapters.map { [$0.title, String(text.dropFirst($0.start).prefix(3)), "\($0.level)"] } == [["One", "One", "0"], ["Deep er", "Dee", "1"], ["Two", "Two", "0"]])
}

/// With POCKET_READER_EPUB set to a real book: the pace without the voice, and the speed of opening it.
@Test(.enabled(if: ProcessInfo.processInfo.environment["POCKET_READER_EPUB"] != nil)) func aRealBook() throws {
    let url = URL(fileURLWithPath: ProcessInfo.processInfo.environment["POCKET_READER_EPUB"]!)
    var book = Book("")
    let opening = try ContinuousClock().measure { book = Book(Book.clean(try EPUB.read(url).text)) }
    let words = book.paragraphs.flatMap { Words.tokens($0.text, from: $0.start) }
    let minutes = words.reduce(0) { $0 + Words.seconds($1.text, wordsPerMinute: 300) } / 60
    print("opened in \(opening), \(book.length) characters, \(words.count) words, \(Double(words.count) / minutes) words a minute at 300")
    #expect(abs(Double(words.count) / minutes - 300) < 10)
    var at = 0, pieces = 0
    while let c = book.chunk(from: at, limit: 400) { #expect(c.end > at); at = c.end; pieces += 1 }
    #expect(at == book.length)
    print("\(pieces) chunks")
    let contents = try EPUB.read(url)
    for c in contents.chapters { print(c.level, c.start, c.title, "→", String(book.paragraphs[book.paragraph(at: c.start)].text.prefix(50))) }
    print("cover: \(contents.cover?.count ?? 0) bytes")
}

@Test func aPieceEndsBeforeAHeading() {
    let b = Book("It was dark.\nSecond Part.\nThe rain fell.")
    #expect(b.chunk(from: 0, limit: 400)?.text == "It was dark. Second Part. The rain fell.")
    let cut = b.chunk(from: 0, limit: 400, breaks: [13])
    #expect(cut?.text == "It was dark." && cut?.end == 13)
    #expect(b.chunk(from: 13, limit: 400, breaks: [13])?.text == "Second Part. The rain fell.")
}

@Test func speechPiecesKeepTheMelodyOfASentence() {
    #expect(Sentences.pieces("Short one. Another.", limit: 40) == ["Short one. Another."])
    #expect(Sentences.pieces("  ", limit: 40).isEmpty)
    // A sentence end wins over a fuller piece that would end at a comma.
    #expect(Sentences.pieces("He met Mr. Hall at noon. It was cold, and nobody else came.", limit: 40)
        == ["He met Mr. Hall at noon.", "It was cold, and nobody else came."])
    // One sentence stays whole while it is not much over the limit.
    let bridge = "She bought peaches, bread, and cheese, and then she walked home, slowly, by the river."
    #expect(Sentences.pieces(bridge, limit: 60) == [bridge])
    // The comma before a clause, not the last one that fits.
    #expect(Sentences.pieces(bridge, limit: 40) == ["She bought peaches, bread, and cheese,", "and then she walked home, slowly, by the river."])
    // Without a mark, before a joining word.
    #expect(Sentences.pieces("The men from the harbour carried the boxes to the warehouse because the rain had started early", limit: 40)
        == ["The men from the harbour carried the boxes to the warehouse", "because the rain had started early"])
    #expect(Sentences.isOpen("“Well,”") && Sentences.isOpen("one two") && !Sentences.isOpen("(He left.)") && !Sentences.isOpen("“Why?”"))
    let long = String(repeating: "word ", count: 400)
    let pieces = Sentences.pieces(long, limit: 40)
    #expect(pieces.allSatisfy { $0.count <= 72 } && pieces.joined(separator: " ") == long.trimmingCharacters(in: .whitespaces))
}
