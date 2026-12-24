import Foundation

/// The pictures a reader finds in a text, by the names its figures get: a counter and the file name ("003-map.png"), so two files of one name differ.
struct AssetStore {
    private(set) var files: [String: Data] = [:]
    private var byPath: [String: String] = [:]

    /// The name of a picture already stored from this path.
    func name(ofPath path: String) -> String? { byPath[path] }

    /// A picture written into the text, `data:image/png;base64,…`. Nil for damaged data and for an SVG, which has no pixels to store.
    mutating func inline(_ source: String) -> String? {
        guard source.hasPrefix("data:image/"), let comma = source.firstIndex(of: ","), source[..<comma].contains(";base64"),
              let data = Data(base64Encoded: String(source[source.index(after: comma)...])), !data.isEmpty else { return nil }
        let kind = source.dropFirst(11).prefix { $0 != ";" && $0 != "," }
        guard !kind.contains("svg") else { return nil }
        return add(data, called: "inline.\(kind == "jpeg" ? "jpg" : String(kind))")
    }

    /// A picture read from the file at `path`.
    mutating func add(_ data: Data, path: String) -> String {
        let base = (path as NSString).lastPathComponent.map { $0.isLetter || $0.isNumber || ".-_".contains($0) ? String($0) : "_" }.joined()
        let name = add(data, called: base)
        byPath[path] = name
        return name
    }

    private mutating func add(_ data: Data, called base: String) -> String {
        let name = String(format: "%03d-%@", files.count + 1, base)
        files[name] = data
        return name
    }
}
