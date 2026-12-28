import Foundation
import Testing
@testable import ReaderCore

// Pages are 400 x 600 points; body text is 10 points.

private let sentence = "the quick brown fox jumps over the lazy dog and runs far away"

private func prose(_ y: Double, lines n: Int = 3) -> [PDFLine] {
    (0..<n).map { PDFLine(sentence, size: 10, x: 50, y: y + Double($0) * 12, width: 300) }
}

private func rule(_ x: Double, _ y: Double, _ width: Double) -> PDFPath { PDFPath(x: x, y: y, width: width, height: 0) }

/// A chart: axes, ticks and a curve between y 150 and 270 on the left half, with tick numbers and axis words beside them.
private func chart() -> (paths: [PDFPath], lines: [PDFLine]) {
    var paths = [PDFPath(x: 80, y: 150, width: 0, height: 100), rule(80, 250, 200)]
    for i in 0..<6 { paths.append(PDFPath(x: 80 + Double(i) * 40, y: 250, width: 0, height: 3, filled: true)) }
    for i in 0..<5 { paths.append(PDFPath(x: 77, y: 150 + Double(i) * 25, width: 3, height: 0, filled: true)) }
    paths.append(PDFPath(x: 82, y: 160, width: 190, height: 80, curved: true))
    paths.append(PDFPath(x: 82, y: 190, width: 190, height: 50, curved: true))
    var lines: [PDFLine] = []
    for i in 0..<6 { lines.append(PDFLine("\(i * 200)", size: 7, x: 76 + Double(i) * 40, y: 256, width: 16)) }
    for i in 0..<5 { lines.append(PDFLine("\(2.5 - Double(i) * 0.5)", size: 7, x: 56, y: 146 + Double(i) * 25, width: 18)) }
    lines.append(PDFLine("Billion of tokens", size: 7, x: 140, y: 268, width: 70))
    lines.append(PDFLine("Training loss", size: 7, x: 40, y: 135, width: 55))
    return (paths, lines)
}

private func build(_ lines: [PDFLine], paths: [PDFPath], images: [PDFImage] = []) -> (text: String, structure: Structure, page: PDFPageLayout) {
    var page = PDFPageLayout(width: 400, height: 600, lines: lines, images: images, paths: paths)
    page.images += PDFFigures.regions(in: page).enumerated().map { PDFImage(asset: "p1-v\($0.offset + 1).jpg", x: $0.element.x, y: $0.element.y, width: $0.element.width, height: $0.element.height, table: $0.element.isTable) }
    let (text, structure, _) = PDFText.build([page])
    return (text, structure, page)
}

@Test func aChartWithItsLabelsIsOnePictureAndTheLabelsAreNotSpoken() {
    let c = chart()
    let lines = prose(60) + c.lines + [PDFLine("Figure 1: Loss over train tokens.", size: 10, x: 50, y: 290, width: 220)] + prose(330)
    let (text, structure, page) = build(lines, paths: c.paths)
    #expect(PDFFigures.regions(in: page).count == 1)
    #expect(structure.figures.count == 1)
    #expect(!text.contains("Billion") && !text.contains("Training loss") && !text.contains("600") && !text.contains("2.5"))
    #expect(text.contains("Figure 1: Loss over train tokens."))
    #expect(structure.figures[0].caption == (text as NSString).range(of: "Figure 1").location)
    #expect(text.contains(sentence))
    #expect(Book.clean(text) == text)
    #expect(structure.validated(for: Book(text)) == structure)
}

@Test func aFigureIsAnchoredBeforeItsCaption() {
    let c = chart()
    let (text, structure, _) = build(prose(60) + c.lines + [PDFLine("Figure 1: Loss.", size: 10, x: 50, y: 290, width: 80)] + prose(330), paths: c.paths)
    #expect(structure.figures[0].at == (text as NSString).range(of: "Figure 1").location)
}

@Test func tableRulesWithoutCurvesDoNotMakeAChart() {
    var paths = [rule(60, 100, 280), rule(60, 120, 280), rule(60, 200, 280)]
    paths.append(PDFPath(x: 60, y: 100, width: 280, height: 12, filled: true))
    let lines = [PDFLine("model  size  score", size: 9, x: 70, y: 105, width: 150), PDFLine("a  1.0  2.0", size: 9, x: 70, y: 130, width: 90), PDFLine("b  3.0  4.0", size: 9, x: 70, y: 150, width: 90)]
    var page = PDFPageLayout(width: 400, height: 600, lines: lines, paths: paths)
    #expect(PDFFigures.plotRegions(in: page, body: 10, avoiding: []).isEmpty)
    // Without a caption, a few rows of words are not a table either.
    #expect(PDFFigures.regions(in: page).isEmpty)
    page.lines.append(PDFLine("Table 1: Scores.", size: 10, x: 60, y: 215, width: 90))
    #expect(PDFFigures.regions(in: page).map(\.isTable) == [true])
}

@Test func aSingleRuleIsNothing() {
    let page = PDFPageLayout(width: 400, height: 600, lines: prose(60) + prose(300), paths: [rule(50, 200, 300)])
    #expect(PDFFigures.regions(in: page).isEmpty)
    // Nor an underline and a header rule.
    let two = PDFPageLayout(width: 400, height: 600, lines: prose(60), paths: [rule(50, 30, 300), rule(50, 80, 100), rule(50, 580, 300)])
    #expect(PDFFigures.regions(in: two).isEmpty)
}

@Test func aTableBecomesAPictureItsCellsAreNotSpokenAndItsCaptionStays() {
    let rows = ["Model  Params  Score", "alpha  7B  61.5", "beta  13B  64.0", "gamma  33B  71.2"]
    var lines = prose(60)
    lines.append(PDFLine("Table 2: Results on the test set.", size: 10, x: 50, y: 150, width: 200))
    for (i, r) in rows.enumerated() { lines.append(PDFLine(r, size: 9, x: 70, y: 175 + Double(i) * 14, width: 140)) }
    lines += prose(300)
    let paths = [rule(60, 170, 280), rule(60, 190, 280), rule(60, 234, 280)]
    let (text, structure, page) = build(lines, paths: paths)
    #expect(PDFFigures.regions(in: page).map(\.isTable) == [true])
    #expect(structure.figures.count == 1)
    #expect(!text.contains("alpha") && !text.contains("61.5") && !text.contains("Params"))
    #expect(text.contains("Table 2: Results on the test set."))
    // The caption is above: it belongs to the figure that follows it.
    #expect(structure.figures[0].caption == (text as NSString).range(of: "Table 2").location)
    #expect(structure.figures[0].at > structure.figures[0].caption!)
    #expect(Book.clean(text) == text)
    #expect(structure.validated(for: Book(text)) == structure)
}

@Test func twoStackedTablesWithTheirOwnCaptionsAreTwoPictures() {
    var lines: [PDFLine] = []
    var paths: [PDFPath] = []
    for (k, top) in [100.0, 300.0].enumerated() {
        lines.append(PDFLine("Table \(k + 1): Numbers.", size: 10, x: 60, y: top - 30, width: 100))
        for i in 0..<3 { lines.append(PDFLine("r\(i)  \(i + 1).5  \(i + 2).25", size: 9, x: 70, y: top + 8 + Double(i) * 14, width: 80)) }
        paths += [rule(60, top, 280), rule(60, top + 4 + 3 * 14, 280)]
    }
    #expect(PDFFigures.regions(in: PDFPageLayout(width: 400, height: 600, lines: lines, paths: paths)).count == 2)
}

@Test func picturesThatSitTogetherAreAnchoredAtTheirOwnCaptionText() {
    // Four portraits in a block with the names in a cell of it, then a new section further down.
    let images = [PDFImage(asset: "a.jpg", x: 50, y: 60, width: 80, height: 100), PDFImage(asset: "b.jpg", x: 140, y: 60, width: 80, height: 100),
                  PDFImage(asset: "c.jpg", x: 50, y: 170, width: 80, height: 100), PDFImage(asset: "d.jpg", x: 140, y: 170, width: 80, height: 100),
                  PDFImage(asset: "e.jpg", x: 230, y: 60, width: 80, height: 100)]
    var lines = [PDFLine("Flight 93 Left to right, Ziad Jarrah and others, hijackers.", size: 10, x: 230, y: 180, width: 150)]
    lines.append(PDFLine("Assistance from Hezbollah", size: 14, bold: true, x: 50, y: 330, width: 200))
    lines += prose(360)
    let (text, structure, _) = build(lines, paths: [], images: images)
    #expect(structure.figures.count == 5)
    let caption = (text as NSString).range(of: "Flight 93").location
    #expect(structure.figures.allSatisfy { $0.at == caption })
}


@Test func aSmallOrnamentWithNoCaptionIsNotAPicture() {
    var paths: [PDFPath] = []
    for i in 0..<30 { paths.append(PDFPath(x: 150 + Double(i % 6) * 8, y: 60 + Double(i / 6) * 8, width: 6, height: 6, curved: true)) }
    #expect(PDFFigures.regions(in: PDFPageLayout(width: 400, height: 600, lines: prose(200), paths: paths)).isEmpty)
}

@Test func aRowOfColumnWordsAboveTheFirstRuleDoesNotBreakTheTable() {
    let lines = [PDFLine("params dimension nheads nlayers learning rate batch size ntokens", size: 9, x: 70, y: 105, width: 260), PDFLine("6.7B 4096 32 32 3.0e-4 4M 1.0T", size: 9, x: 70, y: 130, width: 200),
                 PDFLine("13B 5120 40 40 3.0e-4 4M 1.0T", size: 9, x: 70, y: 144, width: 200), PDFLine("Table 2: Model sizes.", size: 10, x: 70, y: 175, width: 120)]
    let paths = [rule(60, 95, 280), rule(60, 120, 280), rule(60, 165, 280)]
    let r = PDFFigures.regions(in: PDFPageLayout(width: 400, height: 600, lines: lines, paths: paths))
    #expect(r.count == 1 && r[0].y <= 95)
}

@Test func figuresGetTheirPlaceOnThePageAndTheirSize() throws {
    var first = PDFPageLayout(width: 612, height: 792, lines: []), second = first
    first.images = [PDFImage(asset: "p1-1.jpg", x: 10, y: 20, width: 100.5, height: 50)]
    second.images = [PDFImage(asset: "p2-v1.jpg", x: 0, y: 0, width: 2000, height: 1000)]
    var structure = Structure()
    structure.figures = [Figure(at: 0, asset: "p2-v1.jpg"), Figure(at: 5, asset: "p1-1.jpg"), Figure(at: 9, asset: "gone.jpg")]
    structure.placeFigures(in: [first, second], longEdge: 1600)
    #expect(structure.figures.map(\.asset) == ["p2-v1.jpg", "p1-1.jpg"])
    #expect(structure.figures.map(\.region) == [PageBox(page: 1, x: 0, y: 0, width: 2000, height: 1000), PageBox(page: 0, x: 10, y: 20, width: 100.5, height: 50)])
    #expect(structure.figures.map(\.width) == [1600, 302])
    #expect(structure.figures.map(\.height) == [800, 150])
    let read = try JSONDecoder().decode(Structure.self, from: JSONEncoder().encode(structure))
    #expect(read == structure)
}

// MARK: captions and frames

@Test func aCaptionIsALabelAndATitleNotASentenceAboutOne() {
    for text in ["Figure 1: Loss.", "FIGURE 2.4 | A Pattern", "TABLE 5.3 |(Continued)", "Table IV", "Fig. 3. Setup", "Figure 1-1. Roles", "Figure 2.1 The View", "Table A.1: Extra", "Figure 1 |Overview"] {
        #expect(PDFFigures.isCaption(text), "\(text)")
    }
    for text in ["Figure 1.2 presents a model.", "Figure 5.2). The model", "Figure 2-10, each queue", "Tables 2 and 3", "Figure 2-9 and Figure 2-10, with"] {
        #expect(!PDFFigures.isCaption(text), "\(text)")
    }
}

/// Caption, rule, wordy rows, closing rule, source line.
private func framed(closed: Bool = true, bands: Bool = false) -> (lines: [PDFLine], paths: [PDFPath]) {
    var lines = prose(40)
    lines.append(PDFLine("TABLE 4.1 | Ways to plan", size: 9, x: 50, y: 90, width: 120))
    for i in 0..<8 { lines.append(PDFLine("some of the wordy cells that tell what to do and why it is so", size: 8, x: 60, y: 110 + Double(i) * 12, width: 270)) }
    var paths = [rule(50, 103, 300), rule(50, 125, 300)]
    if closed { paths.append(rule(50, 210, 300)); lines.append(PDFLine("Source: Made up for this test.", size: 7, x: 50, y: 214, width: 130)) }
    if bands { paths += [PDFPath(x: 50, y: 125, width: 300, height: 30, filled: true), PDFPath(x: 50, y: 180, width: 300, height: 30, filled: true)] }
    return (lines + prose(250), paths)
}

@Test func aFramedTableWithProseInItIsOnePictureWithItsSource() {
    let f = framed()
    let (text, structure, page) = build(f.lines, paths: f.paths)
    let regions = PDFFigures.regions(in: page)
    #expect(regions.count == 1)
    #expect(regions.first.map { $0.y <= 103 && $0.y + $0.height >= 222 && $0.y + $0.height < 250 } == true)
    #expect(!text.contains("wordy cells") && !text.contains("Source:"))
    #expect(structure.figures.count == 1)
    #expect(structure.figures.first?.caption == (text as NSString).range(of: "TABLE 4.1").location)
    #expect(text.contains(sentence))
    #expect(Book.clean(text) == text)
}

@Test func aFrameWithNoClosingRuleEndsAtItsShadedRows() {
    let open = framed(closed: false)
    #expect(PDFFigures.framedRegions(in: PDFPageLayout(width: 400, height: 600, lines: open.lines, paths: open.paths)).isEmpty)
    let banded = framed(closed: false, bands: true)
    let regions = PDFFigures.framedRegions(in: PDFPageLayout(width: 400, height: 600, lines: banded.lines, paths: banded.paths))
    #expect(regions.count == 1)
    #expect(regions.first.map { abs($0.y + $0.height - 212) < 3 } == true)
}

@Test func bodyTextEndsAFrame() {
    // A rule of the same span far below, past body text, is not the closing rule.
    let f = framed()
    let paths = f.paths + [rule(50, 400, 300)]
    let regions = PDFFigures.regions(in: PDFPageLayout(width: 400, height: 600, lines: f.lines + prose(380, lines: 1), paths: paths))
    #expect(regions.allSatisfy { $0.y + $0.height < 240 })
}

@Test func aSidewaysFrameIsFoundAndItsCaptionSpoken() {
    func up(_ text: String, _ size: Double, x: Double) -> PDFLine { PDFLine(spans: [PDFSpan(text, size: size)], x: x, y: 150, width: size, height: 250) }
    var lines = [up("TABLE 4.1 | Ways to plan", 9, x: 60)]
    for i in 0..<5 { lines.append(up("cells of the sideways table", 8, x: 85 + Double(i) * 14)) }
    let paths = [PDFPath(x: 76, y: 80, width: 0, height: 420), PDFPath(x: 340, y: 80, width: 0, height: 420)]
    let (text, structure, page) = build(lines, paths: paths)
    #expect(PDFFigures.regions(in: page).count == 1, "\(PDFFigures.regions(in: page)) \(text) \(structure.figures)")
    #expect(text == "TABLE 4.1 | Ways to plan")
    #expect(structure.figures.map(\.caption) == [0])
}

@Test func aSentenceAFigureInterruptsIsReadWholeAcrossThePage() {
    let start = [PDFLine(sentence, x: 50, y: 530, width: 300), PDFLine("and then the negotiator who is seen to be", x: 50, y: 542, width: 300)]
    let f = framed()
    var second = PDFPageLayout(width: 400, height: 600, lines: Array(f.lines.dropFirst(3).dropLast(3)) + [PDFLine("dealing with a different client.", x: 50, y: 250, width: 160)], paths: f.paths)
    second.images = PDFFigures.regions(in: second).map { PDFImage(asset: "p2-v1.jpg", x: $0.x, y: $0.y, width: $0.width, height: $0.height, table: true) }
    let (text, structure, _) = PDFText.build([PDFPageLayout(width: 400, height: 600, lines: prose(60) + start), second])
    #expect(text.contains("seen to be dealing with a different client.\nTABLE 4.1"))
    #expect(structure.figures.first?.caption == (text as NSString).range(of: "TABLE 4.1").location)
}

@Test func aLabelThatEndsAWrappedSentenceIsNotACaption() {
    let lines = [PDFLine(sentence, x: 50, y: 60, width: 300), PDFLine("and all of the reasons for it are listed in full in", x: 50, y: 72, width: 300),
                 PDFLine("Table 9.1.", x: 50, y: 84, width: 50)]
    let (text, structure, _) = PDFText.build([PDFPageLayout(width: 400, height: 600, lines: lines)])
    #expect(text.hasSuffix("listed in full in Table 9.1."))
    #expect(!structure.blocks.contains { $0.kind == .caption })
}

@Test func aCentredSecondLineStaysWithItsCaption() {
    let lines = prose(60) + [PDFLine("Figure 1-1. The parts of the whole made up thing, with all", x: 50, y: 200, width: 300),
                             PDFLine("of their names", x: 165, y: 212, width: 70)] + prose(240)
    let (text, _, _) = PDFText.build([PDFPageLayout(width: 400, height: 600, lines: lines)])
    #expect(text.contains("with all of their names"))
}

@Test func aCaptionVouchesForALowRowOfBoxes() {
    var paths: [PDFPath] = []
    for i in 0..<4 { paths.append(PDFPath(x: 60 + Double(i) * 70, y: 215, width: 60, height: 26)) }
    let lines = prose(60) + [PDFLine("TABLE 3.1 | The steps", size: 9, x: 60, y: 200, width: 100), PDFLine("one two three four", size: 8, x: 70, y: 222, width: 250)] + prose(300)
    let (text, structure, _) = build(lines, paths: paths)
    #expect(structure.figures.count == 1)
    #expect(!text.contains("one two"))
}

@Test func aShortParagraphBetweenMatchingRulesStaysSpoken() {
    let f = framed()
    let paragraph = PDFLine("The result was clear.", size: 10, x: 50, y: 232, width: 90)
    let (text, _, _) = build(f.lines.filter { !$0.text.hasPrefix("Source:") } + [paragraph], paths: f.paths + [rule(50, 245, 300)])
    #expect(text.contains(paragraph.text))
}

@Test func aShortSourceDoesNotTakeTheNextParagraphWithIt() {
    let f = framed()
    let paragraph = PDFLine("Read this too.", size: 7, x: 50, y: 224, width: 80)
    let (text, _, _) = build(f.lines + [paragraph], paths: f.paths)
    #expect(text.contains(paragraph.text))
}

@Test func aHeadingDoesNotTakeTheFollowingCaptionWithIt() {
    let lines = prose(40) + [PDFLine("Results", size: 16, x: 50, y: 110, width: 80),
                             PDFLine("Figure 1: Growth", size: 16, x: 50, y: 130, width: 145)] + prose(320)
    let image = PDFImage(asset: "graph", x: 50, y: 152, width: 300, height: 140)
    let (text, structure, _) = build(lines, paths: [], images: [image])
    #expect(structure.figures.first?.caption == (text as NSString).range(of: "Figure 1").location)
}
