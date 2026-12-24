import Foundation

/// Carries a place from one text to another version of the same book: the saved position of an old import in
/// the text a newer parser makes. Pure and fast enough to run on a whole book.
///
/// The words around the place are matched as an n-gram (12, then 8, 5, 3 words) near the same fraction of the book,
/// ignoring case and punctuation, so a changed apostrophe, a dropped running head, a note moved out of the text
/// or a new heading does not break the match. If no n-gram matches, the same fraction of the new text is used,
/// at the start of a paragraph. The result is always inside the new text.
public enum Alignment {
    /// The offset in `new` of the word that `offset` points at in `old`.
    public static func map(_ offset: Int, from old: String, to new: String) -> Int {
        let newLength = new.utf16.count
        if offset <= 0 || newLength == 0 { return 0 }
        let oldLength = old.utf16.count
        if offset >= oldLength { return newLength }
        let a = words(old), b = words(new)
        guard !a.keys.isEmpty, !b.keys.isEmpty else { return paragraphStart(new, near: Int(Double(newLength) * Double(offset) / Double(oldLength))) }
        let i = max(a.offsets.lastIndex { $0 <= offset } ?? 0, 0)
        let expected = Int((Double(i) / Double(a.keys.count) * Double(b.keys.count)).rounded())
        let narrow = max(b.keys.count / 12, 400)
        for radius in [narrow, b.keys.count] {
            let low = max(expected - radius, 0), high = min(expected + radius, b.keys.count)
            for n in [12, 8, 5, 3] where a.keys.count >= n && high - low >= n {
                var grams: [String: [Int]] = [:]
                for j in low...(high - n) { grams[b.keys[j..<(j + n)].joined(separator: " "), default: []].append(j) }
                var best: (distance: Int, word: Int)?
                // The n-grams that contain the word, nearest the place first.
                for s in Array((max(i - n + 1, 0)...min(i, a.keys.count - n))).sorted(by: { abs($0 - (i - n / 2)) < abs($1 - (i - n / 2)) }) {
                    guard let hits = grams[a.keys[s..<(s + n)].joined(separator: " ")] else { continue }
                    for j in hits {
                        let word = j + (i - s), distance = abs(word - expected)
                        if word < b.keys.count, best == nil || distance < best!.distance { best = (distance, word) }
                    }
                    if best != nil { break }
                }
                if let best { return b.offsets[best.word] }
            }
            if radius >= b.keys.count { break }
        }
        return paragraphStart(new, near: Int(Double(newLength) * Double(offset) / Double(oldLength)))
    }

    /// How much of `old` is in `new`: the share of 40 runs of eight words, spread over `old`, that `new` has somewhere.
    /// Near 1 for two readings of one book, near 0 for two books.
    public static func overlap(_ old: String, _ new: String) -> Double {
        let a = words(old).keys, b = words(new).keys
        let n = 8
        guard a.count >= n, b.count >= n else { return 0 }
        var grams = Set<String>()
        for j in 0...(b.count - n) { grams.insert(b[j..<(j + n)].joined(separator: " ")) }
        let samples = min(40, a.count - n + 1)
        let hits = (0..<samples).filter { k in
            let s = k * (a.count - n) / max(samples - 1, 1)
            return grams.contains(a[s..<(s + n)].joined(separator: " "))
        }.count
        return Double(hits) / Double(samples)
    }

    /// The words of a text as comparison keys (letters and digits, lower case) and their UTF-16 offsets.
    /// Dashes separate words; a word with no letter or digit is skipped.
    static func words(_ text: String) -> (keys: [String], offsets: [Int]) {
        var keys: [String] = [], offsets: [Int] = []
        var key = "", start = 0, at = 0
        func close() {
            if !key.isEmpty { keys.append(key); offsets.append(start) }
            key = ""
        }
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace || scalar == "—" || scalar == "–" {
                close()
            } else if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                if key.isEmpty { start = at }
                key.unicodeScalars.append(contentsOf: String(scalar).lowercased().unicodeScalars)
            }
            at += scalar.utf16.count
        }
        close()
        return (keys, offsets)
    }

    private static func paragraphStart(_ text: String, near offset: Int) -> Int {
        let ns = text as NSString
        let at = min(max(offset, 0), ns.length)
        let line = ns.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: at))
        return line.location == NSNotFound ? 0 : line.upperBound
    }
}
