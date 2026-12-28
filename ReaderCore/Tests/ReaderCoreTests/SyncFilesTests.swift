import Foundation
import Testing
import ZIPFoundation
@testable import ReaderCore

private func temporary() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("sync-\(UUID())")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

// MARK: Keys and wire types

@Test func checksumsMatchTheStandard() throws {
    #expect(Checksum.sha256("") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    #expect(Checksum.sha256("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    #expect(Checksum.sha256(String(repeating: "a", count: 1_000_000)) == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    let file = try temporary().appendingPathComponent("a")
    let data = Data((0..<700_001).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    try data.write(to: file)
    #expect(try Checksum.sha256(contentsOf: file) == Checksum.sha256(data))
}

@Test func theKeyPrefersTheAddressThenTheFileThenTheText() throws {
    let folder = try temporary()
    let text = folder.appendingPathComponent("t"), source = folder.appendingPathComponent("s")
    try "abc".write(to: text, atomically: true, encoding: .utf8)
    try "xyz".write(to: source, atomically: true, encoding: .utf8)
    let asked = URL(string: "https://a.example/short")!, given = URL(string: "https://a.example/long")!
    #expect(try BookKey.make(urls: [asked, given], source: source, text: text) == "url:https://a.example/long")
    #expect(try BookKey.make(urls: [], source: source, text: text) == "file:" + Checksum.sha256("xyz"))
    #expect(try BookKey.make(urls: [], source: nil, text: text) == "text:" + Checksum.sha256("abc"))
    #expect(BookKey.text("abc") == "text:" + Checksum.sha256("abc"))
    #expect(BookKey.id("url:x") == Checksum.sha256("url:x"))
}

@Test func unknownKindsAndExtraFieldsAreRead() throws {
    let json = #"""
    {"rev":7,"more":false,"later":true,"changes":[
    {"kind":"shelf","id":"x","at":1,"rev":6,"deleted":false,"data":{"a":[1,2.5,null,true,"b"]}},
    {"kind":"book","id":"y","at":2,"rev":7,"data":{"key":"url:u","title":"T","length":3,"added":4,"mood":"good"},"extra":1}]}
    """#
    let response = try JSONDecoder().decode(SyncResponse.self, from: Data(json.utf8))
    #expect(response.changes.count == 2)
    #expect(response.changes[1].deleted == false)
    #expect(response.changes[1].data.decoded(BookData.self)?.title == "T")
    let again = try JSONDecoder().decode(SyncResponse.self, from: JSONEncoder().encode(response))
    #expect(again == response)
}

// MARK: Places

private let sentence = "The quick brown fox jumps over the lazy dog near the river bank at dawn."
private func novel(_ paragraphs: Int) -> String {
    (0..<paragraphs).map { "Chapter \($0): number\($0) walked to house\($0 * 7) and said word\($0 * 13) aloud. \(sentence)" }
        .joined(separator: "\n")
}

private func offset(of needle: String, in text: String) -> Int {
    text.utf16.distance(from: text.utf16.startIndex, to: text.range(of: needle)!.lowerBound)
}

private func unit(_ text: String, at offset: Int, count: Int) -> String {
    String(decoding: Array(text.utf16)[offset..<min(offset + count, text.utf16.count)], as: UTF16.self)
}

@Test func theSameTextKeepsTheOffset() {
    let text = novel(100)
    for at in [0, 1, 57, 1000, text.utf16.count - 1, text.utf16.count] {
        #expect(Place(offset: at, in: BookText(text), opened: 0).offset(in: BookText(text)) == at)
    }
}

@Test func anotherReadingFindsTheWords() {
    let old = novel(300)
    let new = "A new preface that the old parser dropped.\n" + old.replacingOccurrences(of: "Chapter", with: "Part")
    let at = offset(of: "number150 walked", in: old)
    let found = Place(offset: at, in: BookText(old), opened: 0).offset(in: BookText(new))
    #expect(unit(new, at: found, count: 16) == "number150 walked")
}

@Test func theWordsAreFoundFarFromTheirFraction() {
    let old = novel(2000)
    let new = String(repeating: "Extra matter at the front of the book.\n", count: 5000) + old
    let found = Place(offset: offset(of: "number100 walked", in: old), in: BookText(old), opened: 0).offset(in: BookText(new))
    #expect(unit(new, at: found, count: 16) == "number100 walked")
}

@Test func changedPunctuationAndCaseStillMatch() {
    let old = novel(200)
    let new = old.replacingOccurrences(of: " and said ", with: ", AND said — ")
    let found = Place(offset: offset(of: "house700 and", in: old), in: BookText(old), opened: 0).offset(in: BookText(new))
    #expect(unit(new, at: found, count: 8) == "house700")
}

@Test func theStartStaysTheStartAndTheEndTheEnd() {
    let old = novel(50), new = "Preface.\n" + novel(60)
    #expect(Place(offset: 0, in: BookText(old), opened: 0).offset(in: BookText(new)) == 0)
    #expect(Place(offset: old.utf16.count, in: BookText(old), opened: 0).offset(in: BookText(new)) == new.utf16.count)
    // A trailing line break is not part of the book.
    let broken = old + "\n"
    #expect(Place(offset: old.utf16.count, in: BookText(broken), opened: 0).offset(in: BookText(new)) == new.utf16.count)
    #expect(Place(offset: 10, in: BookText(old), opened: 0).offset(in: BookText("")) == 0)
}

@Test func withoutAMatchTheFractionIsUsed() {
    let old = novel(100)
    let new = (0..<100).map { "Altro testo numero \($0), tutto diverso dal primo." }.joined(separator: "\n")
    let found = Place(offset: old.utf16.count / 2, in: BookText(old), opened: 0).offset(in: BookText(new))
    #expect(abs(Double(found) / Double(new.utf16.count) - 0.5) < 0.05)
}

@Test func aPlaceIsNeverInsideASurrogatePair() {
    let old = String(repeating: "😀", count: 400), new = "x" + String(repeating: "😀", count: 380)
    let units = Array(new.utf16)
    for at in 0...old.utf16.count {
        let place = Place(offset: at, in: BookText(old), opened: 0)
        #expect(!place.before.contains("\u{FFFD}") && !place.after.contains("\u{FFFD}"))
        #expect(place.before.utf16.count <= 64 && place.after.utf16.count <= 64)
        for text in [old, new] {
            let found = place.offset(in: BookText(text))
            #expect(found >= 0 && found <= text.utf16.count)
            if text == new, found < units.count { #expect(!UTF16.isTrailSurrogate(units[found])) }
        }
    }
    var wrong = Place(offset: 3, in: BookText(old), opened: 0)
    wrong.offset = 10_000
    #expect(wrong.offset(in: BookText(old)) == old.utf16.count)
}

@Test func textWithoutSpacesIsMatchedAsItStands() {
    let old = (0..<500).map { "第\($0)章我们在河边看见了一只很大的狗然后回家吃饭" }.joined(separator: "\n")
    let new = "前言\n" + old
    let found = Place(offset: offset(of: "第250章", in: old), in: BookText(old), opened: 0).offset(in: BookText(new))
    // Words are split only at spaces, so the start of the line is as near as the reader's place can be.
    #expect(unit(new, at: found, count: 5) == "第250章")
}

@Test func aPlaceInAVeryLongBookIsFoundFast() {
    let old = novel(22_000)
    #expect(old.utf16.count > 3_000_000)
    let new = "Preface.\n" + old
    let started = Date()
    let place = Place(offset: offset(of: "number11000 walked", in: old), in: BookText(old), opened: 0)
    let found = place.offset(in: BookText(new))
    let none = Place(offset: 1_500_000, in: BookText(novel(100)), opened: 0)
    _ = none.offset(in: BookText(new))
    // A debug build with our own SHA-256; a release build on the phone is many times faster.
    #expect(Date().timeIntervalSince(started) < 20)
    #expect(unit(new, at: found, count: 18) == "number11000 walked")
}

// MARK: The book zip

private func book(in folder: URL) throws -> BookZip.Files {
    let assets = folder.appendingPathComponent("x.assets")
    try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
    func write(_ name: String, _ data: Data) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }
    let files = BookZip.Files(text: try write("x.txt", Data(novel(100).utf8)), details: try write("x.json", Data("{}".utf8)),
                              cover: try write("x.jpg", Data([1, 2, 3])), source: try write("x.source.epub", Data(repeating: 7, count: 5000)),
                              assets: assets)
    _ = try write("x.assets/001-map.png", Data(repeating: 9, count: 3000))
    _ = try write("x.assets/002-città.jpg", Data([4]))
    return files
}

@Test func aBookGoesThroughTheZipAsItWas() throws {
    let folder = try temporary()
    let files = try book(in: folder)
    let zip = folder.appendingPathComponent("book.zip")
    let content = try BookZip.pack(files, to: zip)
    #expect(content.sha256 == (try Checksum.sha256(contentsOf: zip)))
    #expect(content.bytes == (try Data(contentsOf: zip).count))
    let out = folder.appendingPathComponent("out")
    let unpacked = try BookZip.unpack(zip, sha256: content.sha256, into: out)
    #expect(try Data(contentsOf: unpacked.text) == Data(contentsOf: files.text))
    #expect(unpacked.source?.lastPathComponent == "source.epub")
    #expect(try Data(contentsOf: unpacked.source!) == Data(contentsOf: files.source!))
    #expect(try FileManager.default.contentsOfDirectory(atPath: unpacked.assets!.path).count == 2)
    // Pictures and the source are stored; the text is compressed.
    let archive = try Archive(url: zip, accessMode: .read, pathEncoding: nil)
    #expect(archive["assets/001-map.png"]?.isCompressed == false)
    #expect(archive["source.epub"]?.isCompressed == false)
    #expect(archive["text.txt"]?.isCompressed == true)

    let small = try BookZip.pack(BookZip.Files(text: files.text, details: files.details, cover: folder.appendingPathComponent("none.jpg")), to: zip)
    let two = try BookZip.unpack(zip, sha256: small.sha256, into: folder.appendingPathComponent("two"))
    #expect(two.cover == nil && two.source == nil && two.assets == nil)
}

private struct Bad {
    var name: String
    var data = Data([1])
    var type = Entry.EntryType.file
}

private func unpack(_ entries: [Bad], limits: BookZip.Limits = .init(), sha: String? = nil,
                    required: Bool = true) throws -> BookZip.Files {
    let folder = try temporary()
    let zip = folder.appendingPathComponent("bad.zip")
    do {
        let archive = try Archive(url: zip, accessMode: .create, pathEncoding: nil)
        for entry in (required ? [Bad(name: "text.txt"), Bad(name: "details.json")] : []) + entries {
            try archive.addEntry(with: entry.name, type: entry.type, uncompressedSize: Int64(entry.data.count),
                                 compressionMethod: .deflate) { position, size in
                entry.data.subdata(in: Int(position)..<Int(position) + size)
            }
        }
    }
    let out = folder.appendingPathComponent("out")
    do {
        return try BookZip.unpack(zip, sha256: sha ?? Checksum.sha256(contentsOf: zip), into: out, limits: limits)
    } catch {
        #expect(!FileManager.default.fileExists(atPath: out.path))
        throw error
    }
}

@Test(arguments: ["../x", "/etc/passwd", "assets/../x", "assets/a/b", "assets/.hidden", "assets/", "other.txt", "source.exe",
                  "Text.txt", "assets\\x", "assets/a\\b", "./text.txt"])
func aNameOutsideTheContractIsRefused(_ name: String) {
    #expect(throws: BookZip.Failure.badName(name)) { try unpack([Bad(name: name)]) }
}

@Test func linksFoldersAndRepeatsAreRefused() {
    #expect(throws: BookZip.Failure.notAFile("cover.jpg")) { try unpack([Bad(name: "cover.jpg", data: Data("/etc/passwd".utf8), type: .symlink)]) }
    #expect(throws: BookZip.Failure.duplicate("text.txt")) { try unpack([Bad(name: "text.txt")]) }
    #expect(throws: BookZip.Failure.duplicate("assets/A")) { try unpack([Bad(name: "assets/a"), Bad(name: "assets/A")]) }
}

@Test func aBombIsRefused() {
    let big = Data(count: 100_000)
    #expect(throws: BookZip.Failure.tooLarge) { try unpack([Bad(name: "assets/a", data: big)], limits: .init(entry: 50_000)) }
    #expect(throws: BookZip.Failure.tooLarge) {
        try unpack([Bad(name: "assets/a", data: big), Bad(name: "assets/b", data: big)], limits: .init(total: 150_000))
    }
    #expect(throws: BookZip.Failure.tooLarge) { try unpack([Bad(name: "assets/a")], limits: .init(entries: 2)) }
}

@Test func aWrongSumOrAMissingFileIsRefused() {
    #expect(throws: BookZip.Failure.checksum) { try unpack([], sha: Checksum.sha256("no")) }
    #expect(throws: BookZip.Failure.missing("text.txt")) { try unpack([Bad(name: "details.json")], required: false) }
    #expect(throws: BookZip.Failure.missing("details.json")) { try unpack([Bad(name: "text.txt")], required: false) }
}

@Test func aZipThatLiesAboutASizeIsRefused() throws {
    let folder = try temporary()
    let zip = folder.appendingPathComponent("lie.zip")
    let size = 70_001
    do {
        let archive = try Archive(url: zip, accessMode: .create, pathEncoding: nil)
        for name in ["text.txt", "details.json"] {
            try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(size), compressionMethod: .deflate) { p, n in
                Data(count: n)
            }
        }
    }
    // Every stated uncompressed size becomes 5.
    var bytes = [UInt8](try Data(contentsOf: zip))
    let stated = [UInt8]([0x71, 0x11, 0x01, 0x00])
    for i in 0..<(bytes.count - 3) where Array(bytes[i..<i + 4]) == stated { bytes.replaceSubrange(i..<i + 4, with: [5, 0, 0, 0]) }
    try Data(bytes).write(to: zip)
    #expect(throws: (any Error).self) {
        try BookZip.unpack(zip, sha256: Checksum.sha256(contentsOf: zip), into: folder.appendingPathComponent("out"))
    }
}
