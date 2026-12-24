import Foundation
import Testing
@testable import ReaderCore

/// What the web-article build (PR 6) wrote to `{id}.json`: made with that build's own `Details`, `Structure`, `Block`,
/// `Run` and `Figure` types and a plain `JSONEncoder`. Text of the article:
/// "Intro heading / A paragraph with bold and italic words. / Quote line / First item / Second item / Figure caption / Last paragraph".
private let mainFormat = #"""
{"structure":{"figures":[{"sourceIndex":5,"height":450,"name":"9F2A1C3E-0000-4000-8000-000000000001.jpg","alt":"A chart","at":88,"width":800,"identity":"https:\/\/example.com\/a.jpg"},{"at":117,"name":"9F2A1C3E-0000-4000-8000-000000000002.jpg","width":400,"height":400}],"blocks":[{"at":0,"kind":{"heading":{"_0":2}},"runs":[]},{"at":14,"kind":{"paragraph":{}},"runs":[{"length":4,"italic":false,"bold":true,"at":31},{"length":6,"italic":true,"bold":false,"at":40}]},{"at":54,"kind":{"quote":{}},"runs":[]},{"at":65,"kind":{"list":{"_0":"•"}},"runs":[]},{"at":76,"kind":{"list":{"_0":"2."}},"runs":[]},{"at":88,"kind":{"caption":{}},"runs":[]},{"at":103,"kind":{"paragraph":{}},"runs":[]}]},"missingImages":1,"source":"https:\/\/example.com\/post","chapters":[],"pages":[]}
"""#
private let mainText = "Intro heading\nA paragraph with bold and italic words.\nQuote line\nFirst item\nSecond item\nFigure caption\nLast paragraph"

@Test func detailsFromTheWebArticleBuildStillDecode() throws {
    let details = try JSONDecoder().decode(Details.self, from: Data(mainFormat.utf8))
    #expect(details.source == URL(string: "https://example.com/post") && details.missingImages == 1)
    let book = Book(mainText)
    let structure = try #require(details.structure).validated(for: book)
    let kinds = structure.blocks.map { [$0.kind.rawValue, String($0.level), $0.number.map(String.init) ?? "-", String($0.quote)] }
    #expect(kinds == [["heading", "2", "-", "0"], ["paragraph", "0", "-", "1"], ["listItem", "1", "-", "0"], ["listItem", "1", "2", "0"], ["caption", "0", "-", "0"]])
    #expect(structure.runs.map { $0.style } == [.bold, .italic])
    let paragraph = book.paragraphs[1]
    #expect(structure.runs.map { (paragraph.text as NSString).substring(with: NSRange(location: $0.at - paragraph.start, length: $0.length)) } == ["bold", "italic"])
    #expect(structure.figures.map(\.asset) == ["9F2A1C3E-0000-4000-8000-000000000001.jpg", "9F2A1C3E-0000-4000-8000-000000000002.jpg"])
    let first = structure.figures[0]
    #expect(first.at == book.paragraphs[5].start && first.caption == first.at && first.alt == "A chart")
    #expect(first.width == 800 && first.height == 450 && first.identity == "https://example.com/a.jpg" && first.sourceIndex == 5)
    #expect(structure.figures[1].at == book.length && structure.figures[1].caption == nil)
}

@Test func theCurrentFormatKeepsItsFiguresAndSource() throws {
    var details = try JSONDecoder().decode(Details.self, from: Data(mainFormat.utf8))
    details.structure = details.structure?.validated(for: Book(mainText))
    let again = try JSONDecoder().decode(Details.self, from: JSONEncoder().encode(details))
    #expect(again == details)
    let written = String(data: try JSONEncoder().encode(details.structure), encoding: .utf8)
    #expect(written?.contains("\"asset\"") == true)
}

@Test func anArticleIsBuiltAsCleanTextWithStructure() throws {
    let items = [
        ArticleText.Item(kind: "heading", level: 2, parts: [.init(text: "  Big   news ")]),
        ArticleText.Item(kind: "paragraph", parts: [.init(text: "It was "), .init(text: "very", bold: true), .init(text: " good, "), .init(text: "really", italic: true), .init(text: ".")]),
        ArticleText.Item(kind: "image", caption: "A chart"),
        ArticleText.Item(kind: "list", ordinal: 1, parts: [.init(text: "One")]),
        ArticleText.Item(kind: "list", parts: [.init(text: "Line a\nLine b")]),
        ArticleText.Item(kind: "quote", parts: [.init(text: "To be")]),
        ArticleText.Item(kind: "image", caption: nil),
        ArticleText.Item(kind: "paragraph", parts: [.init(text: "   ")]),
    ]
    let pictures = [2: ArticleText.Picture(asset: "a.jpg", width: 800, height: 450, alt: "Chart", identity: "https://x/a.jpg"),
                    6: ArticleText.Picture(asset: "b.jpg", width: 10, height: 10)]
    let (text, structure) = ArticleText.build(items, pictures: pictures)
    #expect(Book.clean(text) == text)
    #expect(text == "Big news\nIt was very good, really.\nA chart\nOne\nLine a\nLine b\nTo be")
    let book = Book(text)
    #expect(structure.validated(for: book) == structure)
    #expect(structure.blocks.map(\.kind) == [.heading, .caption, .listItem, .listItem, .listItem, .paragraph])
    #expect(structure.blocks.first { $0.kind == .listItem }?.number == 1)
    #expect(structure.blocks.filter { $0.kind == .listItem }.map(\.continued) == [false, false, true])
    #expect(structure.blocks.last?.quote == 1)
    #expect(structure.runs.map { (text as NSString).substring(with: NSRange(location: $0.at, length: $0.length)) } == ["very", "really"])
    let chart = structure.figures[0]
    #expect(chart.at == book.paragraphs[2].start && chart.caption == chart.at && chart.sourceIndex == 2 && chart.identity == "https://x/a.jpg")
    #expect(structure.figures[1].at == book.length && structure.figures[1].asset == "b.jpg")
}

@Test func aLongArticleParagraphIsCutAsBookCleanCutsIt() {
    let sentence = "This is one sentence of the article. "
    let long = String(repeating: sentence, count: 80)
    let (text, structure) = ArticleText.build([.init(kind: "paragraph", parts: [.init(text: long)])], pictures: [:])
    #expect(Book.clean(text) == text && Book.clean(long) == text)
    #expect(structure.blocks.count == text.split(separator: "\n").count - 1)
    #expect(structure.blocks.allSatisfy { $0.continued })
}
