import Foundation

/// The text and structure of a web article, from the blocks the page extractor found.
///
/// It goes through `StructureBuilder`, like EPUB and Markdown, so the text is already clean (`Book.clean(text) == text`)
/// and every offset is computed on the final text. A picture is a zero-length figure above the paragraph that follows it.
public enum ArticleText {
    /// A stretch of an inline run with its emphasis.
    public struct Part: Sendable {
        public var text: String
        public var bold: Bool
        public var italic: Bool

        public init(text: String, bold: Bool = false, italic: Bool = false) {
            self.text = text
            self.bold = bold
            self.italic = italic
        }
    }

    /// One block of the page: "heading", "quote", "list", "image" or anything else for a paragraph.
    public struct Item: Sendable {
        public var kind: String
        public var level: Int?
        public var ordinal: Int?
        public var parts: [Part]
        public var caption: String?

        public init(kind: String, level: Int? = nil, ordinal: Int? = nil, parts: [Part] = [], caption: String? = nil) {
            self.kind = kind
            self.level = level
            self.ordinal = ordinal
            self.parts = parts
            self.caption = caption
        }
    }

    /// A picture that was downloaded for the "image" item at `index`.
    public struct Picture: Sendable {
        public var asset: String
        public var width: Int
        public var height: Int
        public var alt: String?
        /// The address it came from.
        public var identity: String?

        public init(asset: String, width: Int, height: Int, alt: String? = nil, identity: String? = nil) {
            self.asset = asset
            self.width = width
            self.height = height
            self.alt = alt
            self.identity = identity
        }
    }

    /// `pictures` is keyed by the index of its item in `items`; an image item with no picture leaves only its caption.
    public static func build(_ items: [Item], pictures: [Int: Picture]) -> (text: String, structure: Structure) {
        var builder = StructureBuilder()

        func write(_ parts: [Part], _ context: StructureBuilder.Context, number: Int? = nil) {
            builder.context = context
            builder.freshItem = context.kind == .listItem
            builder.itemNumber = number
            for part in parts {
                var style: Run.Style = []
                if part.italic { style.insert(.italic) }
                if part.bold { style.insert(.bold) }
                builder.style = style
                // A line break inside a stretch starts a new paragraph, as in `Book.clean`.
                let lines = part.text.components(separatedBy: .newlines)
                for (index, line) in lines.enumerated() {
                    if index > 0 { builder.flush() }
                    builder.add(line)
                }
            }
            builder.style = []
            builder.flush()
        }

        for (index, item) in items.enumerated() {
            switch item.kind {
            case "image":
                var figure: Int?
                if let picture = pictures[index] {
                    let alt = picture.alt.flatMap { $0.isEmpty ? nil : $0 }
                    figure = builder.addFigure(asset: picture.asset, alt: alt, width: picture.width, height: picture.height,
                                               identity: picture.identity, sourceIndex: index)
                }
                if let caption = item.caption, !caption.isEmpty {
                    let before = builder.captionCount
                    write([Part(text: caption)], StructureBuilder.Context(kind: .caption))
                    if let figure, builder.captionCount > before, let start = builder.captionStart {
                        builder.setCaption(of: figure, to: start)
                    }
                }
            case "heading":
                write(item.parts, StructureBuilder.Context(kind: .heading, level: min(max(item.level ?? 2, 1), 6)))
            case "quote":
                write(item.parts, StructureBuilder.Context(kind: .paragraph, quote: 1))
            case "list":
                write(item.parts, StructureBuilder.Context(kind: .listItem, level: 1), number: item.ordinal)
            default:
                write(item.parts, StructureBuilder.Context())
            }
        }
        return builder.finish()
    }
}
