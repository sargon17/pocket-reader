import Foundation

/// The rules for reading a book's file again with a newer parser and putting the result in the place of the old reading.
public enum Upgrade {
    /// Where the saved place of `oldText` is in `newText`. A book not started (0) stays not started, so the reader may still open it where
    /// its body begins; any other place follows the words and is always inside the new text.
    public static func position(_ old: Int, from oldText: String, to newText: String) -> Int {
        guard old > 0 else { return 0 }
        return min(Alignment.map(old, from: oldText, to: newText), newText.utf16.count)
    }

    /// Whether a new reading of the file would lose pictures the book has. A Markdown file names pictures that lie beside it, and the
    /// kept copy of the file has no such folder, so a read of it finds none; an EPUB or a PDF carries its pictures. The old reading stays then.
    public static func losesPictures(old: Structure?, new: Structure?, fileType: String) -> Bool {
        fileType.lowercased().hasPrefix("m") && (old?.figures.count ?? 0) > (new?.figures.count ?? 0)
    }
}
