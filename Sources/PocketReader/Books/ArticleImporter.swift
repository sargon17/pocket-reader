import Foundation
import ImageIO
import ReaderCore
import UniformTypeIdentifiers
import WebKit

enum ArticleImporter {
    enum Failure: LocalizedError {
        case unreadable, extractionUnavailable
        var errorDescription: String? {
            switch self {
            case .unreadable: "This page does not contain a readable public article."
            case .extractionUnavailable: "Article extraction could not start."
            }
        }
    }

    private struct Result: Decodable, Sendable {
        var title: String
        var byline: String
        var blocks: [Item]
    }

    private struct Item: Decodable, Sendable {
        struct Part: Decodable, Sendable {
            var text: String
            var bold: Bool
            var italic: Bool
        }

        var kind: String
        var level: Int?
        var ordinal: Int?
        var parts: [Part]?
        var urls: [String]?
        var caption: String?
        var alt: String?
    }

    private struct Image: Sendable {
        var data: Data
        var width: Int
        var height: Int
    }

    static func read(_ url: URL) async throws -> ImportedText {
        let source: URL
        let article: Result
        if let id = ArticleInbox.xStatusID(url) {
            let endpoint = URL(string: "https://api.fxtwitter.com/status/\(id)")!
            let page = try await ArticleNetwork.fetch(endpoint, maxBytes: 4_000_000, accepts: ["application/json"])
            guard let json = String(data: page.data, encoding: .utf8) else { throw Failure.unreadable }
            source = URL(string: "https://x.com/i/status/\(id)")!
            article = try await parse(json, source: source, statusID: id)
        } else {
            let page = try await ArticleNetwork.fetch(url, maxBytes: 4_000_000,
                                                       accepts: ["text/html", "application/xhtml+xml"])
            source = page.url
            article = try await parse(html(from: page), source: source)
        }
        try Task.checkCancellation()

        let media = article.blocks.indices.filter { article.blocks[$0].kind == "image" }
        let candidates = Array(media.prefix(40))
        let images = await withTaskGroup(of: (Int, Image?).self) { group in
            var pending = candidates.makeIterator()
            group.addTask {
                try? await Task.sleep(for: .seconds(30))
                return (-1, nil)
            }
            var active = min(4, candidates.count)
            for _ in 0..<active {
                guard let index = pending.next() else { break }
                let urls = article.blocks[index].urls ?? []
                group.addTask { (index, await image(urls)) }
            }
            var images = [Int: Image]()
            var bytes = 0
            while active > 0, let (index, image) = await group.next(), index >= 0 {
                active -= 1
                if let image, image.data.count <= 20_000_000 - bytes {
                    bytes += image.data.count
                    images[index] = image
                }
                if let next = pending.next() {
                    let urls = article.blocks[next].urls ?? []
                    group.addTask { (next, await Self.image(urls)) }
                    active += 1
                }
            }
            group.cancelAll()
            return images
        }
        try Task.checkCancellation()

        let items = article.blocks.map { item in
            ArticleText.Item(kind: item.kind, level: item.level, ordinal: item.ordinal,
                             parts: (item.parts ?? []).map { ArticleText.Part(text: $0.text, bold: $0.bold, italic: $0.italic) },
                             caption: item.caption)
        }
        var pictures = [Int: ArticleText.Picture]()
        var assets = [String: Data]()
        for (index, image) in images {
            let name = UUID().uuidString + ".jpg"
            assets[name] = image.data
            let alt = article.blocks[index].alt.flatMap { $0.isEmpty ? nil : $0 }
            pictures[index] = ArticleText.Picture(asset: name, width: image.width, height: image.height, alt: alt,
                                                  identity: article.blocks[index].urls?.first)
        }
        let (body, built) = ArticleText.build(items, pictures: pictures)
        guard !body.isEmpty else { throw Failure.unreadable }
        return ImportedText(title: article.title, author: article.byline.isEmpty ? nil : article.byline, body: body,
                            details: Details(structure: built.validated(for: Book(body)), source: source, missingImages: media.count - images.count),
                            assets: assets)
    }

    private static func html(from page: ArticleNetwork.Payload) throws -> String {
        if let encoding = page.contentType.range(of: "charset=", options: .caseInsensitive) {
            let charset = page.contentType[encoding.upperBound...].prefix { $0 != ";" }
                .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'")))
            let identifier = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            if identifier != kCFStringEncodingInvalidId,
               let html = String(data: page.data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(identifier))) {
                return html
            }
        }
        guard let html = String(data: page.data, encoding: .utf8) ??
                String(data: page.data, encoding: .windowsCP1252) else { throw Failure.unreadable }
        return html
    }

    private static func image(_ urls: [String]) async -> Image? {
        let types: Set<String> = ["image/jpeg", "image/png", "image/gif", "image/webp", "image/avif"]
        for candidate in urls {
            guard !Task.isCancelled else { return nil }
            guard let url = URL(string: candidate),
                  let payload = try? await ArticleNetwork.fetch(url, maxBytes: 8_000_000, accepts: types),
                  let source = CGImageSourceCreateWithData(payload.data as CFData, nil),
                  let identifier = CGImageSourceGetType(source) as String?,
                  let mediaType = UTType(identifier), mediaType.conforms(to: .image),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 2, height > 2, width <= 12_000, height <= 12_000, width * height <= 55_000_000,
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1600
                  ] as CFDictionary)
            else { continue }
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else {
                continue
            }
            CGImageDestinationAddImage(destination, thumbnail, [kCGImageDestinationLossyCompressionQuality: 0.84] as CFDictionary)
            if CGImageDestinationFinalize(destination) {
                return Image(data: output as Data, width: thumbnail.width, height: thumbnail.height)
            }
        }
        return nil
    }

    /// The page scripts, in the app's resources; a test or `swift run` has no bundle and reads them in the repository.
    private static func script(_ name: String) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: "js", subdirectory: "Article") { return url }
        #if DEBUG
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../Resources/Article")
        return folder.appendingPathComponent(name + ".js").standardizedFileURL
        #else
        return nil
        #endif
    }

    @MainActor private static func parse(_ input: String, source: URL, statusID: String = "") async throws -> Result {
        guard let library = script("ArticleReadability"), let extractor = script("ArticleExtract") else {
            throw Failure.extractionUnavailable
        }
        let program = try String(contentsOf: library, encoding: .utf8) + "\n" +
            String(contentsOf: extractor, encoding: .utf8)
        let rules = """
        [{"trigger":{"url-filter":".*"},"action":{"type":"block"}}]
        """
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        guard let list = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "PocketArticleOffline", encodedContentRuleList: rules
        ) else { throw Failure.extractionUnavailable }
        configuration.userContentController.add(list)
        let webView = WKWebView(frame: .zero, configuration: configuration)
        let value = try await webView.callAsyncJavaScript(
            program + "\nreturn JSON.stringify(statusID ? extractXArticle(input, statusID) : extractArticle(input, pageURL));",
            arguments: ["input": input, "pageURL": source.absoluteString, "statusID": statusID], in: nil, contentWorld: .defaultClient
        )
        guard let json = value as? String, json != "null" else { throw Failure.unreadable }
        return try JSONDecoder().decode(Result.self, from: Data(json.utf8))
    }
}
