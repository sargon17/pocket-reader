import PDFKit
import PDFSelectionFonts
import XCTest

final class PDFSelectionFontsTests: XCTestCase {
    private final class MissingFontSelection: PDFSelection {
        var failures = 0
        var attempts = 0

        override var attributedString: NSAttributedString? {
            attempts += 1
            if attempts <= failures {
                NSException(name: .invalidArgumentException, reason: "object cannot be nil (key: NSFont)").raise()
            }
            return NSAttributedString(string: "Body text")
        }
    }

    func testTransientFontFailureRetriesOnce() {
        let selection = MissingFontSelection(document: PDFDocument())
        selection.failures = 1
        XCTAssertEqual(PRAttributedString(selection)?.string, "Body text")
        XCTAssertEqual(selection.attempts, 2)
    }

    func testPersistentFontFailureReturnsNilForPlainTextFallback() {
        let selection = MissingFontSelection(document: PDFDocument())
        selection.failures = 2
        XCTAssertNil(PRAttributedString(selection))
        XCTAssertEqual(selection.attempts, 2)
    }
}
