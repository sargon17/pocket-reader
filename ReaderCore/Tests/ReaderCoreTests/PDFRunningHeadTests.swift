import Testing
@testable import ReaderCore

private func withHead(_ lines: [PDFLine]) -> PDFPageLayout {
    PDFPageLayout(width: 400, height: 600, lines: lines + [
        PDFLine("The complete sentence in the main body stays on the page.", y: 90),
        PDFLine("The lower text also stays exactly where it belongs.", y: 102)
    ])
}

@Test func changingRunningHeadsFollowPrintedNumbers() {
    let labels = ["42 Beginning", "Methods 43", "44 Materials", "Laboratory 45", "46 Results", "Conclusion 47"]
    var pages = labels.map { withHead([PDFLine($0, size: 8, y: 25)]) }
    pages[1] = withHead([PDFLine(labels[1], size: 8.5, y: 25.1)])
    pages[2].lines.insert(PDFLine("Read item 44", size: 8, y: 49), at: 1)
    pages[3].lines.insert(PDFLine("See table 12", size: 8, y: 25), at: 0)
    pages[4].lines.insert(PDFLine("46 Sample questions", size: 15, y: 25), at: 0)
    let text = PDFText.build(pages).text
    for label in labels { #expect(!text.contains(label)) }
    #expect(text.contains("Read item 44"))
    #expect(text.contains("See table 12"))
    #expect(text.contains("46 Sample questions"))
}

@Test func numberedFootersCanUseRomanNumerals() {
    let labels = ["iv Contents", "Introduction v", "vi Foreword", "Acknowledgements vii"]
    let pages = labels.map { withHead([PDFLine($0, size: 8, y: 570)]) }
    let text = PDFText.build(pages).text
    for label in labels { #expect(!text.contains(label)) }
}

@Test func unrelatedNumbersInTheMarginStay() {
    let labels = ["Count to 13", "Repeat step 6", "See diagram 93", "See page 82"]
    let pages = labels.map { withHead([PDFLine($0, size: 8, y: 25)]) }
    let text = PDFText.build(pages).text
    for label in labels { #expect(text.contains(label)) }
}

@Test func runningHeadSharingALineWithATitleLeavesTheTitle() {
    var pages = (1...3).map { withHead([PDFLine("Section \($0)", size: 8, y: 25)]) }
    let fused = PDFLine(spans: [PDFSpan("A different section 4", size: 8), PDFSpan("The title", size: 13)],
                        x: 30, y: 25, width: 185, height: 15)
    pages.append(withHead([fused]))
    let text = PDFText.build(pages).text
    #expect(text.contains("The title"))
    #expect(!text.contains("different section"))
}
