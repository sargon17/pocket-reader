import Foundation

enum HTMLToken: Equatable {
    /// Tag and attribute names are lower case; the namespace prefix of a tag is dropped (`svg:image` is `image`).
    /// Attribute values are decoded.
    case start(String, [String: String], selfClosing: Bool)
    case end(String)
    /// Decoded text.
    case text(String)
}

/// A tolerant HTML and XHTML tokenizer. Real EPUB pages are often not well-formed, so this never fails: unclosed
/// tags, bare `&`, stray `<`, missing quotes and unterminated comments all give some tokens.
enum HTMLTokenizer {
    private static let rawText: Set<String> = ["script", "style", "title", "textarea"]

    static func tokens(_ html: String) -> [HTMLToken] {
        let b = Array(html.utf8)
        var out: [HTMLToken] = []
        var i = 0, textStart = 0
        func flush(_ to: Int) {
            if to > textStart { out.append(.text(Entities.decode(String(decoding: b[textStart..<to], as: UTF8.self)))) }
        }
        func starts(_ u: [UInt8], at i: Int) -> Bool {
            guard i + u.count <= b.count else { return false }
            for k in 0..<u.count where lower(b[i + k]) != u[k] { return false }
            return true
        }
        func find(_ u: [UInt8], from i: Int) -> Int? {
            var k = i
            while k < b.count { if b[k] == u[0], starts(u, at: k) { return k }; k += 1 }
            return nil
        }
        let commentOpen = Array("<!--".utf8), commentClose = Array("-->".utf8), cdataOpen = Array("<![cdata[".utf8), cdataClose = Array("]]>".utf8)
        while i < b.count {
            guard b[i] == 0x3C else { i += 1; continue }
            let next = i + 1 < b.count ? b[i + 1] : 0
            if starts(commentOpen, at: i) {
                flush(i)
                i = (find(commentClose, from: i + 4) ?? b.count - 3) + 3
                textStart = i
            } else if starts(cdataOpen, at: i) {
                flush(i)
                let end = find(cdataClose, from: i + 9) ?? b.count
                if end > i + 9 { out.append(.text(String(decoding: b[(i + 9)..<end], as: UTF8.self))) }
                i = end + 3
                textStart = i
            } else if next == 0x21 || next == 0x3F { // <!DOCTYPE …> and <?xml …?>
                flush(i)
                i = (b[i...].firstIndex(of: 0x3E) ?? b.count) + 1
                textStart = i
            } else if next == 0x2F, i + 2 < b.count, isLetter(b[i + 2]) { // </name>
                flush(i)
                var j = i + 2
                while j < b.count, !isSpace(b[j]), b[j] != 0x3E { j += 1 }
                out.append(.end(tagName(b[(i + 2)..<j])))
                i = (b[j...].firstIndex(of: 0x3E) ?? b.count) + 1
                textStart = i
            } else if isLetter(next) {
                flush(i)
                var j = i + 1
                while j < b.count, !isSpace(b[j]), b[j] != 0x3E, b[j] != 0x2F { j += 1 }
                let name = tagName(b[(i + 1)..<j])
                var attributes: [String: String] = [:], selfClosing = false
                while j < b.count {
                    while j < b.count, isSpace(b[j]) { j += 1 }
                    guard j < b.count else { break }
                    if b[j] == 0x3E { j += 1; break }
                    if b[j] == 0x2F { if j + 1 < b.count, b[j + 1] == 0x3E { selfClosing = true; j += 2; break }; j += 1; continue }
                    let nameStart = j
                    while j < b.count, !isSpace(b[j]), b[j] != 0x3D, b[j] != 0x3E, b[j] != 0x2F { j += 1 }
                    let key = String(decoding: b[nameStart..<j], as: UTF8.self).lowercased()
                    while j < b.count, isSpace(b[j]) { j += 1 }
                    var value = ""
                    if j < b.count, b[j] == 0x3D {
                        j += 1
                        while j < b.count, isSpace(b[j]) { j += 1 }
                        if j < b.count, b[j] == 0x22 || b[j] == 0x27 {
                            let quote = b[j]
                            let vs = j + 1
                            j = b[vs...].firstIndex(of: quote) ?? b.count
                            value = String(decoding: b[vs..<j], as: UTF8.self)
                            j = min(j + 1, b.count)
                        } else {
                            let vs = j
                            while j < b.count, !isSpace(b[j]), b[j] != 0x3E { j += 1 }
                            value = String(decoding: b[vs..<j], as: UTF8.self)
                        }
                    }
                    if !key.isEmpty, attributes[key] == nil { attributes[key] = Entities.decode(value) }
                }
                out.append(.start(name, attributes, selfClosing: selfClosing))
                i = j
                if rawText.contains(name), !selfClosing {
                    let close = find(Array("</\(name)".utf8), from: i) ?? b.count
                    out.append(.end(name))
                    i = close < b.count ? (b[close...].firstIndex(of: 0x3E) ?? b.count - 1) + 1 : b.count
                }
                textStart = i
            } else {
                i += 1
            }
        }
        flush(b.count)
        return out
    }

    private static func lower(_ c: UInt8) -> UInt8 { c >= 0x41 && c <= 0x5A ? c + 32 : c }
    private static func isLetter(_ c: UInt8) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) }
    private static func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C }

    private static func tagName(_ bytes: ArraySlice<UInt8>) -> String {
        let name = String(decoding: bytes, as: UTF8.self).lowercased()
        return name.split(separator: ":").last.map(String.init) ?? name
    }
}
