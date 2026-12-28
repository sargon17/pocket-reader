import Foundation
import Testing
@testable import ReaderCore

// Pages are 400 x 600 points. Body text is 10 points at 5 points a letter, 12 points between lines, a full line 60 letters.

private let full = "the quick brown fox jumps over the lazy dog and runs far away"  // 61 letters

/// A paragraph as lines: full lines, then the rest. `indent` shifts the first line.
private func lines(_ texts: [String], y: Double, x: Double = 50, indent: Double = 0, size: Double = 10, bold: Bool = false) -> [PDFLine] {
    texts.enumerated().map { i, text in
        PDFLine(text, size: size, bold: bold, x: x + (i == 0 ? indent : 0), y: y + Double(i) * 12)
    }
}

private func page(_ lines: [PDFLine], images: [PDFImage] = []) -> PDFPageLayout { PDFPageLayout(width: 400, height: 600, lines: lines, images: images) }

private func paragraphs(_ text: String) -> [String] { text.components(separatedBy: "\n") }

private func kind(_ structure: Structure, _ text: String, _ needle: String) -> Block? {
    let at = (text as NSString).range(of: needle).location
    return structure.blocks.first { $0.at == at }
}

private func expectContract(_ text: String, _ structure: Structure) {
    #expect(Book.clean(text) == text)
    #expect(structure.validated(for: Book(text)) == structure)
}

/// Six pages of body text with a running head and a page number, a real heading and a bullet list on page 2.
private func sample() -> [PDFPageLayout] {
    (0..<6).map { n in
        var l: [PDFLine] = [PDFLine("THE BOOK OF PLANES \(n + 10)", size: 9, x: 50, y: 25, width: 200)]
        if n == 1 {
            l += [PDFLine("2.1 A Real Heading", size: 16, bold: true, x: 50, y: 70, width: 160)]
            l += lines([full, full, "and ends here."], y: 100)
            l += [PDFLine("• First item of the list that runs on a long", x: 66, y: 150, width: 250), PDFLine("second line of the first item.", x: 76, y: 162, width: 150),
                  PDFLine("• Second item is short.", x: 66, y: 174, width: 110)]
            l += lines([full, "and ends again."], y: 200)
        } else {
            l += lines([full, full, full, "and ends here."], y: 70)
            l += lines([full, full, "and ends again."], y: 130, indent: 12)
        }
        l += [PDFLine("\(n + 10)", size: 9, x: 195, y: 570, width: 10)]
        return page(l)
    }
}

@Test func runningHeadsAndPageNumbersLeave() {
    let (text, structure, starts) = PDFText.build(sample())
    #expect(!text.contains("THE BOOK") && !text.contains("PLANES"))
    #expect(!paragraphs(text).contains { $0.trimmingCharacters(in: .decimalDigits).isEmpty })
    #expect(starts.count == 6 && zip(starts, starts.dropFirst()).allSatisfy(<))
    #expect(text.hasPrefix(full))
    expectContract(text, structure)
}

@Test func headingsComeFromSize() {
    let (text, structure, _) = PDFText.build(sample())
    let heading = kind(structure, text, "2.1 A Real Heading")
    #expect(heading?.kind == .heading && heading?.level == 1)
    #expect(structure.blocks.filter { $0.kind == .heading }.count == 1)
    #expect(paragraphs(text).contains("2.1 A Real Heading"))
}

@Test func boldNumberedLineAtBodySizeIsASubheading() {
    var p = sample()
    p[2].lines += lines(["3.4 Mathematical reasoning"], y: 300, bold: true)
    p[2].lines += lines([full, "end."], y: 320)
    let (text, structure, _) = PDFText.build(p)
    #expect(kind(structure, text, "3.4 Mathematical reasoning")?.kind == .heading)
    // A bold line inside running text is not one.
    var q = sample()
    q[2].lines.insert(PDFLine("Bold lead-in sentence runs on.", bold: true, x: 50, y: 66), at: 1)
    let (text2, structure2, _) = PDFText.build(q)
    #expect(kind(structure2, text2, "Bold lead-in")?.kind != .heading)
}

@Test func bulletsBecomeListItemsWithoutTheMarker() {
    let (text, structure, _) = PDFText.build(sample())
    let items = structure.blocks.filter { $0.kind == .listItem }
    #expect(items.count == 2)
    #expect(!text.contains("•"))
    let first = kind(structure, text, "First item")
    #expect(first?.kind == .listItem && first?.level == 1)
    #expect(text.contains("First item of the list that runs on a long second line of the first item."))
    #expect(kind(structure, text, "Second item is short.")?.kind == .listItem)
}

@Test func paragraphsBreakOnIndentAndShortLines() {
    let (text, _, _) = PDFText.build(sample())
    #expect(paragraphs(text).contains("\(full) \(full) \(full) and ends here."))
}

@Test func endnoteNumbersFusedToWordsBecomeSilent() {
    let marked = PDFLine(spans: [PDFSpan("It was working on the issue.", size: 10), PDFSpan("161", size: 6.5)], x: 50, y: 70, width: 300, height: 12)
    let more = [PDFLine("Between 9:34 and 9:38, the controller saw it,but did not act.", x: 62, y: 82), PDFLine("The end.", y: 94, width: 40)]
    let (text, structure, _) = PDFText.build([page([marked] + more)])
    #expect(text.contains("issue. Between 9:34 and 9:38, the controller saw it, but did not act."))
    #expect(!text.contains("161"))
    expectContract(text, structure)
}

@Test func footnoteBodiesLeaveTheFlowAndBecomeNotes() {
    let body = PDFLine(spans: [PDFSpan("We release all our models to the research community", size: 10), PDFSpan("1", size: 6), PDFSpan(".", size: 10)], x: 50, y: 100, width: 280, height: 12)
    let after = PDFLine("Then the next sentence follows here for a while.", y: 112, width: 240)
    let note = PDFLine(spans: [PDFSpan("1", size: 6), PDFSpan("https://github.com/example/llama", size: 8)], x: 50, y: 560, width: 150, height: 10)
    let (text, structure, _) = PDFText.build([page([body, after, note])])
    #expect(text == "We release all our models to the research community. Then the next sentence follows here for a while.")
    #expect(structure.notes.count == 1)
    let n = structure.notes[0]
    #expect(n.label == "1" && n.text == "https://github.com/example/llama")
    #expect(text.slice(n.at - 9, n.at) == "community")
    expectContract(text, structure)
}

@Test func symbolMarkersTouchingNamesAreNotesToo() {
    let names = PDFLine(spans: [PDFSpan("Hugo Touvron", size: 10), PDFSpan("∗", size: 7), PDFSpan(", Thibaut Lavril", size: 10)], x: 50, y: 100, width: 250, height: 12)
    let note = PDFLine(spans: [PDFSpan("∗", size: 6), PDFSpan("Equal contribution.", size: 8)], x: 50, y: 560, width: 100, height: 10)
    let more = (1...4).map { PDFLine("Another line of ordinary text number \($0) sits here.", y: 100 + Double($0) * 14, width: 250) }
    let (text, structure, _) = PDFText.build([page([names] + more + [note])])
    #expect(text.hasPrefix("Hugo Touvron, Thibaut Lavril"))
    #expect(!text.contains("Equal"))
    #expect(structure.notes.map(\.text) == ["Equal contribution."])
}

@Test func missingSpacesAfterPunctuationAreRestored() {
    #expect(PDFText.repairSpacing("At 9:38,the controller said:Hello.The end.") == "At 9:38, the controller said: Hello. The end.")
    #expect(PDFText.repairSpacing("Between 9:34 and 9:38 on 3.14 and 1,000 e.g. i.e. U.S.A. Ph.D") == "Between 9:34 and 9:38 on 3.14 and 1,000 e.g. i.e. U.S.A. Ph.D")
    #expect(PDFText.repairSpacing("See https://example.com/a.B and www.apple.com or me@host.Org, ok") == "See https://example.com/a.B and www.apple.com or me@host.Org, ok")
    #expect(PDFText.repairSpacing("He said.“Go ahead.”The flight did not respond.") == "He said. “Go ahead.” The flight did not respond.")
    #expect(PDFText.repairSpacing("Mr.Smith went; then left") == "Mr. Smith went; then left")
    #expect(PDFText.repairSpacing("flagged by CAPPS.The Hazmi in Washington, D.C.The precise time; U.S.Army") == "flagged by CAPPS. The Hazmi in Washington, D.C. The precise time; U.S. Army")
    #expect(PDFText.repairSpacing("std::vector and C++ and 12:30pm and a:b") == "std::vector and C++ and 12:30pm and a: b")
}

@Test func hyphenatedWordsAreJoined() {
    let l = [PDFLine("Words broken across a line are joined, like con-", y: 70, width: 290), PDFLine("tinues here, and a well-", y: 82, width: 290),
             PDFLine("known compound keeps its hyphen, as in well-known facts.", y: 94, width: 290), PDFLine("The state-", y: 106, width: 60), PDFLine("of-the-art ends here.", y: 118, width: 100)]
    let (text, _, _) = PDFText.build([page(l)])
    #expect(text.contains("like continues here"))
    #expect(text.contains("a well-known compound"))
    #expect(text.contains("state-of-the-art"))
    #expect(!text.contains("con-"))
}

@Test func equalsSignAtLineEndIsAHyphen() {
    let l = [PDFLine("Words that a file sets with an equals sign, as in ear=", y: 70, width: 290), PDFLine("lier text, are joined; but a sum a = b stays.", y: 82, width: 290)]
    let (text, _, _) = PDFText.build([page(l)])
    #expect(text.contains("earlier text"))
    #expect(text.contains("a = b"))
}

@Test func sentencesContinueAcrossPages() {
    let a = page(lines([full, full, "and then the sentence runs"], y: 70))
    let b = page(lines(["on to the next page and ends."], y: 70))
    let (text, _, starts) = PDFText.build([a, b])
    #expect(text == "\(full) \(full) and then the sentence runs on to the next page and ends.")
    #expect(starts[1] > starts[0] && starts[1] < text.utf16.count)
}

@Test func picturesAreFiguresAboveTheNextParagraphAndTheirLabelsAreDropped() {
    var l = lines([full, "ends here."], y: 70)
    l += [PDFLine("7:59 Takeoff", x: 120, y: 200, width: 60), PDFLine("8:14 Last radio call", x: 120, y: 214, width: 90)]
    l += lines([full, "after the picture."], y: 330, indent: 12)
    let image = PDFImage(asset: "p1-1.jpg", x: 100, y: 190, width: 200, height: 120)
    let tiny = PDFImage(asset: "p1-2.jpg", x: 10, y: 10, width: 20, height: 10)
    let (text, structure, _) = PDFText.build([page(l, images: [image, tiny])])
    #expect(!text.contains("Takeoff") && !text.contains("8:14"))
    #expect(structure.figures.map(\.asset) == ["p1-1.jpg"])
    #expect(structure.figures[0].at == (text as NSString).range(of: "\(full) after").location)
    expectContract(text, structure)
}

@Test func captionsAreSpoken() {
    var l = lines([full, "ends."], y: 70)
    l += lines(["Figure 3: A map of the route flown that day."], y: 400, indent: 0)
    let (text, structure, _) = PDFText.build([page(l, images: [PDFImage(asset: "a.jpg", x: 60, y: 200, width: 250, height: 150)])])
    #expect(kind(structure, text, "Figure 3")?.kind == .caption)
    #expect(structure.figures.first?.caption == (text as NSString).range(of: "Figure 3").location)
}

@Test func twoColumnsKeepTheirOrder() {
    let left = lines(["Left column first line runs", "down the page here.", "More left text goes on", "and on to the end."], y: 70, x: 40)
    let right = lines(["Right column text starts", "after the left one ends", "and goes on here."], y: 70, x: 220)
    let (text, _, _) = PDFText.build([page(left + right)])
    #expect(text.hasPrefix("Left column first line runs down the page here."))
    #expect(text.contains("and on to the end. Right column text starts") || text.contains("Right column text starts after the left one ends"))
}

// MARK: - Captions under pictures

@Test func wordsUnderSmallPicturesAreOwnParagraphs() {
    var l = lines([full, "arriving at the airport in New York. He gave"], y: 70)
    l += [PDFLine("American Airlines", size: 9, x: 60, y: 213, width: 73), PDFLine("Flight 11", size: 9, x: 60, y: 224, width: 36),
          PDFLine("Left to right, Mohamed", size: 10, x: 60, y: 238, width: 80), PDFLine("Atta, pilot", size: 10, x: 60, y: 250, width: 50)]
    l += lines(["his address as the hotel, and then went on to"], y: 94)
    let images = [PDFImage(asset: "p1-1.jpg", x: 60, y: 120, width: 86, height: 90)]
    let (text, structure, _) = PDFText.build([page(l, images: images)])
    let parts = paragraphs(text)
    #expect(parts.contains("American Airlines Flight 11 Left to right, Mohamed Atta, pilot"))
    #expect(parts.contains { $0.hasPrefix("the quick") && $0.hasSuffix("He gave his address as the hotel, and then went on to") })
    #expect(kind(structure, text, "American Airlines")?.kind == .caption)
    expectContract(text, structure)
}

@Test func columnWidePictureKeepsTheUsualRule() {
    var l = [PDFLine("Text under a full width picture that goes on", x: 50, y: 300, width: 300)]
    l += lines([full, "and ends here."], y: 312)
    let images = [PDFImage(asset: "p1-1.jpg", x: 50, y: 90, width: 300, height: 200)]
    let (text, _, _) = PDFText.build([page(l, images: images)])
    #expect(paragraphs(text).count == 1)
}

@Test func bodyTextUnderAFigureInOneColumnStaysBody() {
    // A two-column page: a figure fills the left column's top, body text follows it, and a heading starts a section.
    var l = [PDFLine("Figure 1: Training loss over tokens.", size: 9, x: 40, y: 150, width: 150)]
    l += [PDFLine("To further improve training", x: 40, y: 175, width: 160), PDFLine("efficiency we use a faster kernel.", x: 40, y: 187, width: 160)]
    l += [PDFLine("2.4 Efficient implementation", size: 10, bold: true, x: 40, y: 212, width: 130)]
    l += [PDFLine("We make several optimizations", x: 40, y: 235, width: 160), PDFLine("to improve the speed of models.", x: 40, y: 247, width: 160)]
    l += lines(["Right column text goes on", "down the page here."], y: 70, x: 220)
    let image = PDFImage(asset: "a.jpg", x: 40, y: 60, width: 160, height: 85)
    let (text, structure, _) = PDFText.build([page(l, images: [image])])
    #expect(paragraphs(text).contains { $0.hasPrefix("To further improve") && !$0.contains("Figure") })
    #expect(kind(structure, text, "To further")?.kind == nil)
    #expect(kind(structure, text, "2.4 Efficient")?.kind == .heading)
    #expect(paragraphs(text).contains { $0.hasPrefix("We make several") })
    #expect(kind(structure, text, "We make")?.kind == nil)
    #expect(kind(structure, text, "Figure 1")?.kind == .caption)
    expectContract(text, structure)
}

@Test func aCaptionEndsWhereItsSizeOrItsParagraphEnds() {
    var l = lines([full, "ends."], y: 70)
    l += [PDFLine("Figure 2: A map of the route flown that day by", size: 9, x: 50, y: 300, width: 240), PDFLine("all four aircraft before they were taken.", size: 9, x: 50, y: 311, width: 200)]
    l += lines([full, "text goes on after the figure."], y: 330)
    let (text, structure, _) = PDFText.build([page(l, images: [PDFImage(asset: "a.jpg", x: 60, y: 150, width: 250, height: 140)])])
    #expect(paragraphs(text).contains("Figure 2: A map of the route flown that day by all four aircraft before they were taken."))
    #expect(kind(structure, text, "the quick brown fox jumps over the lazy dog and runs far away text")?.kind != .caption)
    #expect(structure.blocks.filter { $0.kind == .caption }.count == 1)
    expectContract(text, structure)
}

@Test func aFigureInTheMiddleOfAParagraphDoesNotBreakIt() {
    var l = lines(["We use 2,000 warmup", "other words"], y: 70)
    l[0] = PDFLine(full + " warmup", x: 50, y: 70, width: 300)
    l[1] = PDFLine("more text before the figure and the", x: 50, y: 82, width: 300)
    l.append(PDFLine("Figure 1: Training loss over tokens.", size: 9, x: 50, y: 300, width: 160))
    l += [PDFLine("steps, and the rest of the sentence ends here.", x: 50, y: 316, width: 220), PDFLine("Next paragraph starts here.", x: 62, y: 328, width: 120)]
    let (text, structure, _) = PDFText.build([page(l, images: [PDFImage(asset: "a.jpg", x: 50, y: 110, width: 200, height: 170)])])
    #expect(paragraphs(text).contains { $0.hasSuffix("and the steps, and the rest of the sentence ends here.") })
    let caption = (text as NSString).range(of: "Figure 1").location
    #expect(kind(structure, text, "Figure 1")?.kind == .caption)
    #expect(caption > (text as NSString).range(of: "steps,").location)
    #expect(structure.figures.count == 1 && structure.figures[0].at == caption && structure.figures[0].caption == caption)
    expectContract(text, structure)
}

@Test func aColumnWideFigureWithALabelKeepsItsCaptionInPlace() {
    // The picture is narrower than 0.45 of the page, yet its "Figure 1:" label puts its caption right under it, in the flow.
    var l = [PDFLine("before the picture we use 2,000 warmup", x: 220, y: 70, width: 160)]
    l += [PDFLine("Figure 1: Training loss over train tokens", size: 9, x: 220, y: 215, width: 160), PDFLine("for all of the models we trained.", size: 9, x: 220, y: 226, width: 130)]
    l += [PDFLine("steps, and vary the learning rate with the size.", x: 220, y: 245, width: 170), PDFLine("Next sentence.", x: 220, y: 257, width: 70)]
    l += lines(["Left column text goes on", "down the page here."], y: 70, x: 40)
    let (text, structure, _) = PDFText.build([page(l, images: [PDFImage(asset: "a.jpg", x: 225, y: 90, width: 150, height: 120)])])
    #expect(paragraphs(text).contains { $0.hasPrefix("before the picture we use 2,000 warmup steps, and vary") })
    #expect(paragraphs(text).contains("Figure 1: Training loss over train tokens for all of the models we trained."))
    #expect(structure.figures.count == 1 && structure.figures[0].caption == (text as NSString).range(of: "Figure 1").location)
    expectContract(text, structure)
}

@Test func aTableAtTheTopOfThePageDoesNotBreakTheSentenceFromThePageBefore() {
    let first = page(lines([full, "To fully benefit from this optimization, we need to"], y: 500))
    var l = [PDFLine("Table 3: Zero-shot performance on tasks.", size: 9, x: 50, y: 60, width: 200)]
    l += lines(["reduce the memory usage of the model by using it.", "Next sentence here."], y: 200)
    let (text, structure, _) = PDFText.build([first, page(l, images: [PDFImage(asset: "t.jpg", x: 50, y: 80, width: 300, height: 100, table: true)])])
    #expect(paragraphs(text).contains { $0.hasSuffix("we need to reduce the memory usage of the model by using it. Next sentence here.") })
    #expect(kind(structure, text, "Table 3")?.kind == .caption)
    #expect(structure.figures.count == 1 && structure.figures[0].caption == (text as NSString).range(of: "Table 3").location)
    expectContract(text, structure)
}

// MARK: - Title

@Test func fileNamesAreNotTitles() {
    for bad in ["201-635.job", "Untitled", "untitled document", "report.indd", "Microsoft Word - memo.doc", "123 456-7", "", "x.PDF"] {
        #expect(PDFText.looksLikeFileName(bad), "\(bad)")
    }
    for good in ["The 9/11 Commission Report", "LLaMA: Open and Efficient Foundation Language Models", "Notes.v2 on planes"] {
        #expect(!PDFText.looksLikeFileName(good), "\(good)")
    }
}

@Test func aFileNameTitleGivesWayToTheFirstLargeHeading() {
    let cover = page([PDFLine("THE 9/11", size: 30, x: 50, y: 100, width: 150), PDFLine("COMMISSION", size: 30, x: 50, y: 140, width: 200), PDFLine("REPORT", size: 30, x: 50, y: 180, width: 120),
                      PDFLine("official edition", size: 10, y: 300)])
    let body = (0..<3).map { _ in page(lines([full, full, full], y: 70)) }
    #expect(PDFText.title(metadata: "201-635.job", layouts: [cover] + body, fallback: "file") == "The 9/11 Commission Report")
    #expect(PDFText.title(metadata: "A Real Title", layouts: [cover] + body, fallback: "file") == "A Real Title")
    #expect(PDFText.title(metadata: "x.doc", layouts: body, fallback: "file") == "file")
}

// MARK: - Words a file ran together

@Test func gluedWordsAreSplitOnlyAfterCommonWords() {
    let cases = [
        "the Taliban in Yemen as Wali": "theTaliban inYemen asWali",
        "New York World Trade Center": "NewYork WorldTrade Center",
        "in New York": "inNewYork",
        "North Tower, the White House.": "NorthTower, theWhite House.",
        "He said that The Plan": "He said thatThe Plan",
        "The Taliban": "TheTaliban",
    ]
    for (want, glued) in cases { #expect(PDFText.splitGluedWords(glued) == want, "\(glued)") }
    // Names, brands, digits and single letters stay as they are.
    for keep in ["McLaughlin", "McCarthy", "MacArthur", "O'Brien", "iPhone", "iPad", "YouTube", "PowerPoint", "JavaScript", "LaTeX", "InDesign",
                 "the9/11 report", "in2Yemen", "aTaliban", "NoSQL", "HeLa", "McDonald's said", "/PortAuthorityPolice/InMemoriam/).", "me@theTaliban.org"] {
        #expect(PDFText.splitGluedWords(keep) == keep, "\(keep)")
    }
    #expect(PDFText.splitGluedWords("Smith and the CIA, an FBI agent") == "Smith and the CIA, an FBI agent")
    #expect(PDFText.splitGluedWords("") == "")
}

@Test func gluedWordsAreSplitInsideTheBuiltText() {
    let l = lines(["The report named theTaliban and al Qaeda, from inYemen to NewYork."], y: 70)
    let (text, structure, _) = PDFText.build([page(l)])
    #expect(text == "The report named the Taliban and al Qaeda, from in Yemen to New York.")
    expectContract(text, structure)
}

// MARK: - Pictures before the first text

@Test func picturesOnPagesBeforeTheFirstTextAreKept() {
    let plate = PDFImage(asset: "p1-1.jpg", x: 50, y: 100, width: 300, height: 300)
    let pages = [page([], images: [plate]), page([], images: [PDFImage(asset: "p2-1.jpg", x: 50, y: 100, width: 300, height: 300)]), page(lines([full, "ends here."], y: 70))]
    let (text, structure, _) = PDFText.build(pages)
    #expect(structure.figures.map(\.asset) == ["p1-1.jpg", "p2-1.jpg"])
    #expect(structure.figures.allSatisfy { $0.at == 0 })
    expectContract(text, structure)
}

@Test func archiveStampIsNotATitle() {
    #expect(PDFText.isArchiveStamp("arXiv:2302.13971v1 [cs.CL] 27 Feb 2023"))
    #expect(!PDFText.isArchiveStamp("LLaMA: Open and Efficient Foundation Language Models"))
}

@Test func shadedBoxWaitsForInterruptedSentence() {
    let before = page(lines([full, "The price includes"], y: 440))
    var inset = page([
        PDFLine("Right column.", x: 220, y: 65),
        PDFLine("BOX 2.3", size: 20, x: 290, y: 30),
        PDFLine("Left column.", x: 30, y: 65),
        PDFLine("The title", size: 13, x: 120, y: 30),
        PDFLine("tax and delivery.", y: 180),
        PDFLine("Next paragraph.", y: 210)
    ])
    inset.paths = [PDFPath(x: 0, y: 0, width: 400, height: 150, filled: true)]
    inset.keepBoxBackgrounds()
    let result = PDFText.build([before, inset])
    #expect(result.text.contains("The price includes tax and delivery.\nBOX 2.3 The title\nLeft column.\nRight column.\nNext paragraph."))
    expectContract(result.text, result.structure)
}

@Test func boxTitleCanEndWithLabelAndSpanTwoLines() {
    var inset = page([
        PDFLine("A long title", size: 13, y: 15),
        PDFLine("in two parts BOX 4.1", size: 13, y: 30),
        PDFLine("The total is", y: 60),
        PDFLine("123", y: 72)
    ])
    inset.paths = [PDFPath(x: 0, y: 0, width: 400, height: 120, filled: true)]
    let result = PDFText.build([inset, page(lines(Array(repeating: full, count: 4), y: 100))])
    #expect(result.text.hasPrefix("BOX 4.1 A long title in two parts\nThe total is 123\n"))
    #expect(result.starts == result.starts.sorted())
}

@Test func wholePageBoxKeepsPageOffsetsInOrder() {
    let before = page(lines([full, "The whole paragraph continues"], y: 460))
    var inset = page([PDFLine("BOX 3.1 An aside", size: 14, y: 30), PDFLine("An example.", y: 65)])
    inset.paths = [PDFPath(x: 0, y: 0, width: 400, height: 600, filled: true)]
    let after = page([PDFLine("on the next page.", x: 70, y: 80)] + lines(["Another thought.", full], y: 130))
    let result = PDFText.build([before, inset, after])
    #expect(result.text.contains("continues on the next page.\nBOX 3.1 An aside\nAn example.\nAnother thought."))
    #expect(result.starts == result.starts.sorted())
    expectContract(result.text, result.structure)
}
