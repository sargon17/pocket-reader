#import "PDFSelectionFonts.h"

NSAttributedString *PRAttributedString(PDFSelection *selection) {
    // PDFKit can try to insert a nil NSFont into its attributes. Swift cannot catch
    // this exception. Retry a transient failure once, then use the reader's plain text.
    for (int attempt = 0; attempt < 2; attempt++) {
        @try {
            return selection.attributedString;
        } @catch (NSException *exception) {
            if (![exception.name isEqualToString:NSInvalidArgumentException] ||
                ![exception.reason containsString:@"object cannot be nil (key: NSFont)"]) {
                @throw;
            }
        }
    }
    return nil;
}
