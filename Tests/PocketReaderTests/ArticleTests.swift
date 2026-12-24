import Foundation
import ReaderCore
import XCTest
@testable import PocketReader

/// Links that wait for their article, and the articles in the library.
@MainActor
final class ArticleTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    func testOnlyOneHTTPSLinkIsAnArticle() {
        XCTAssertEqual(ArticleInbox.articleURL("  HTTPS://Example.com:443/article#section\n")?.absoluteString, "https://example.com/article")
        for text in ["", "http://example.com", "https://user:password@example.com", "Link: https://example.com",
                     "https://example.com and some prose", "https://example.com\nhttps://example.org"] {
            XCTAssertNil(ArticleInbox.articleURL(text), text)
        }
        for link in ["https://x.com/author/status/123?s=46&t=private", "https://twitter.com/i/web/status/123", "https://www.x.com/i/status/123"] {
            XCTAssertEqual(ArticleInbox.xStatusID(URL(string: link)!), "123")
        }
        for link in ["https://x.com.example.org/user/status/123", "https://x.com/i/article/123", "https://x.com/user/status/12a",
                     "https://x.com/user/status/123/photo/1", "https://user@x.com/user/status/123", "http://x.com/user/status/123"] {
            XCTAssertNil(ArticleInbox.xStatusID(URL(string: link)!), link)
        }
    }

    func testTheInboxKeepsEveryLinkAndPutsADamagedOneAside() throws {
        let folder = folder!, inbox = try ArticleInbox(folder: folder)
        let url = URL(string: "https://example.com/article")!
        let first = try inbox.enqueue(url)
        DispatchQueue.concurrentPerform(iterations: 24) { _ in _ = try? ArticleInbox(folder: folder).enqueue(url) }
        let malformed = folder.appendingPathComponent("malformed.json")
        try Data("{".utf8).write(to: malformed)
        let entries = try ArticleInbox(folder: folder).entries()
        XCTAssertTrue(FileManager.default.fileExists(atPath: malformed.appendingPathExtension("invalid").path))
        XCTAssertEqual(entries.first?.id, first.id)
        XCTAssertEqual(Set(entries.map(\.id)).count, 25)
        try inbox.remove(first)
        XCTAssertEqual(try inbox.entries().count, 24)
    }

    private func article(_ url: URL) -> ImportedText {
        var details = Details()
        details.source = url
        return ImportedText(title: "The article", body: "A first line.\nAnd a second one.", details: details)
    }

    private func books() -> Books {
        let books = Books(library: Library(folder: folder.appendingPathComponent("Library", isDirectory: true)))
        let links = folder.appendingPathComponent("Links", isDirectory: true)
        books.inbox = { try ArticleInbox(folder: links) }
        return books
    }

    func testAPastedLinkBecomesAnArticleAndOpens() async throws {
        let books = books(), url = URL(string: "https://example.com/a")!
        books.fetch = { [self] in article($0) }
        books.addText(" https://example.com/a \n")
        while books.isFetching { await Task.yield() }
        let item = try XCTUnwrap(books.library.article(url))
        XCTAssertTrue(item.isArticle)
        XCTAssertEqual(books.selection, item.id)
        XCTAssertEqual(books.pending.count, 0)
        XCTAssertEqual(books.library.books.count, 0)
        // The same link again opens the same article, and reads nothing from the web.
        books.fetch = { _ in throw ImportError.empty }
        books.selection = nil
        books.addText("https://example.com/a")
        while books.isFetching { await Task.yield() }
        XCTAssertEqual(books.selection, item.id)
        XCTAssertEqual(books.library.items.count, 1)
        books.close()
    }

    func testALinkThatFailedWaitsUntilItIsTriedAgainOrRemoved() async throws {
        let books = books(), url = URL(string: "https://example.com/a")!
        books.fetch = { _ in throw ImportError.empty }
        books.addText(url.absoluteString)
        while books.isFetching { await Task.yield() }
        let entry = try XCTUnwrap(books.pending.first)
        XCTAssertNotNil(books.articleErrors[entry.id])
        XCTAssertNil(books.selection)
        books.fetch = { [self] in article($0) }
        await books.fetchArticles(retrying: entry.id)?.value
        XCTAssertNotNil(books.library.article(url))
        XCTAssertTrue(books.articleErrors.isEmpty)

        books.fetch = { _ in throw ImportError.empty }
        books.addText("https://example.com/b")
        while books.isFetching { await Task.yield() }
        books.removeArticle(try XCTUnwrap(books.pending.first).id)
        XCTAssertTrue(books.pending.isEmpty && books.articleErrors.isEmpty)
        books.close()
    }

    func testABookFromBeforeItsFileWasKeptIsReplacedInPlace() async throws {
        let library = Library(folder: folder)
        let flat = "# Title\nSome words of a longer text that stays the same.\nThe last line is here too."
        let old = try await library.add(ImportedText(title: "Notes", body: flat))
        library.setPosition(30, of: old.id, units: 30, seconds: 9)
        let file = folder.appendingPathComponent("Notes.md")
        try Data("# Title\n\nSome words of a **longer** text that stays the same.\n\nThe last line is here too.".utf8).write(to: file)
        let new = try await library.add(try await Importer.read(file))
        XCTAssertEqual(new.id, old.id)
        XCTAssertEqual(library.items.count, 1)
        let (book, details) = try await library.book(new)
        let structure = try XCTUnwrap(details.structure)
        XCTAssertEqual(structure.blocks.first?.kind, .heading)
        XCTAssertTrue(structure.runs.contains { $0.style == .bold })
        XCTAssertEqual(book.sentence(at: new.position).lowerBound, book.sentence(at: 28).lowerBound, "the place moves with the words")
        XCTAssertEqual(library.readingLog.allTime.units, 30)
        library.delete(new.id)
        XCTAssertEqual(library.readingLog.allTime.units, 30, "a deleted text keeps its time")
    }
}
