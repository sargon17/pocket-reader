import Foundation

/// The text of a book as places need it. Making one reads and hashes the whole text, so make it off the main actor.
public struct BookText: Sendable {
    let units: [UInt16]
    let sum: String

    public init(_ body: String) {
        units = Array(body.utf16)
        sum = Checksum.sha256(body)
    }
}

/// Where a reader is in a book, written so that another phone with another reading of the same book finds it:
/// the `data` of a `place`. All offsets and lengths are UTF-16 units.
public struct Place: Codable, Equatable, Sendable {
    public var offset: Int
    /// The length of the text, without line breaks at its end; `offset == length` is the end of the book.
    public var length: Int
    /// The SHA-256 of the text the offset belongs to.
    public var text: String
    /// Up to 64 units on each side of the offset.
    public var before: String
    public var after: String
    /// When the book was last opened, in milliseconds since 1970.
    public var opened: Int

    static let reach = 64

    public init(offset: Int, in body: BookText, opened: Int) {
        let units = body.units
        let end = Self.end(units)
        let at = offset >= end ? end : Self.boundary(max(offset, 0), units)
        self.offset = at
        length = end
        text = body.sum
        var low = max(at - Self.reach, 0)
        if low < at, UTF16.isTrailSurrogate(units[low]) { low += 1 }
        let high = Self.boundary(min(at + Self.reach, units.count), units)
        before = String(decoding: units[low..<at], as: UTF16.self)
        after = String(decoding: units[at..<max(high, at)], as: UTF16.self)
        self.opened = opened
    }

    /// The offset of this place in `body`, which may be another reading of the book. It is never outside `body` and
    /// never inside a surrogate pair. The same text gets the same offset; another one is searched for the words around
    /// the place, near the same fraction of the book; without a match the fraction is used.
    public func offset(in body: BookText) -> Int {
        let units = body.units
        let count = units.count
        if body.sum == text { return Self.boundary(min(max(offset, 0), count), units) }
        if offset <= 0 || count == 0 { return 0 }
        if offset >= length { return count }
        let expected = min(Int(Double(offset) / Double(max(length, 1)) * Double(count)), count - 1)
        for radius in [max(count / 24, 20_000), count] {
            let low = Self.boundary(max(expected - radius, 0), units)
            let high = Self.boundary(min(expected + radius, count), units)
            let near = expected - low
            let window = units[low..<high]
            if let at = exact(in: window, near: near) ?? words(in: window, near: near) { return Self.wordStart(low + at, units) }
            if low == 0, high == count { break }
        }
        return Self.wordStart(min(Alignment.paragraphStart(String(decoding: units, as: UTF16.self), near: expected), count), units)
    }

    /// The text around the place as it was, found again. Returns the offset in `window`.
    private func exact(in window: ArraySlice<UInt16>, near: Int) -> Int? {
        let first = Array(before.utf16), last = Array(after.utf16)
        for (needle, shift) in [(first + last, first.count), (last, 0), (first, first.count)] where needle.count >= 16 {
            var best: Int?
            window.withUnsafeBufferPointer { hay in
                var i = 0
                while i + needle.count <= hay.count {
                    if hay[i] == needle[0] {
                        var j = 1
                        while j < needle.count, hay[i + j] == needle[j] { j += 1 }
                        if j == needle.count, best == nil || abs(i + shift - near) < abs(best! - near) { best = i + shift }
                    }
                    i += 1
                }
            }
            if let best { return min(best, window.count) }
        }
        return nil
    }

    /// Runs of 8, then 5, then 3 words from around the place, ignoring case and punctuation, as `Alignment` does.
    private func words(in window: ArraySlice<UInt16>, near: Int) -> Int? {
        var around = Alignment.words(before + after)
        let split = before.utf16.count
        // A word cut by the edge of the context matches nothing.
        if split >= Self.reach - 1, !around.keys.isEmpty { around.keys.removeFirst(); around.offsets.removeFirst() }
        if after.utf16.count >= Self.reach - 1, !around.keys.isEmpty { around.keys.removeLast(); around.offsets.removeLast() }
        guard around.keys.count >= 3 else { return nil }
        let here = around.offsets.lastIndex { $0 <= split } ?? 0
        let there = Alignment.words(String(decoding: window, as: UTF16.self))
        for n in [8, 5, 3] where around.keys.count >= n && there.keys.count >= n {
            // Runs nearest the place first.
            let runs = (0...(around.keys.count - n)).sorted { abs($0 - (here - n / 2)) < abs($1 - (here - n / 2)) }
            var starts: [String: [Int]] = [:]
            for s in runs { starts[around.keys[s], default: []].append(s) }
            var found: [Int: (distance: Int, offset: Int)] = [:]
            for j in 0...(there.keys.count - n) {
                for s in starts[there.keys[j]] ?? [] where there.keys[j..<(j + n)] == around.keys[s..<(s + n)] {
                    let word = j + here - s
                    guard there.offsets.indices.contains(word) else { continue }
                    let distance = abs(there.offsets[word] - near)
                    if found[s] == nil || distance < found[s]!.distance { found[s] = (distance, there.offsets[word]) }
                }
            }
            if let s = runs.first(where: { found[$0] != nil }) { return found[s]?.offset }
        }
        return nil
    }

    /// The start of the word at `at` as the reader splits words, so that opening the book does not move it again.
    private static func wordStart(_ at: Int, _ units: [UInt16]) -> Int {
        let count = units.count
        guard at > 0, at < count else { return boundary(min(max(at, 0), count), units) }
        func isSpace(_ unit: UInt16) -> Bool { unit == 32 || unit == 10 || unit == 9 || unit == 13 || unit == 160 }
        var low = at
        while low > 0, units[low - 1] != 10, at - low < 2000 || !isSpace(units[low - 1]) { low -= 1 }
        var high = at
        while high < count, units[high] != 10, high - at < 200 || !isSpace(units[high]) { high += 1 }
        let tokens = Words.tokens(String(decoding: units[low..<high], as: UTF16.self), from: low)
        return (tokens.last { $0.offset <= at } ?? tokens.first)?.offset ?? boundary(at, units)
    }

    static func boundary(_ at: Int, _ units: [UInt16]) -> Int {
        at > 0 && at < units.count && UTF16.isTrailSurrogate(units[at]) ? at - 1 : at
    }

    private static func end(_ units: [UInt16]) -> Int {
        var end = units.count
        while end > 0, units[end - 1] == 10 { end -= 1 }
        return end
    }
}
