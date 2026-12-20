import AppKit
import ImageIO
import SwiftUI

/// The cover of a text, or a plain one with its title.
struct CoverView: View {
    let item: LibraryItem
    let file: URL
    /// The longest side, in points.
    let side: CGFloat
    @State private var image: NSImage?
    @State private var isLoaded = false
    @Environment(\.displayScale) private var scale

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFit() } else if isLoaded { plain } else { Color.clear.aspectRatio(2 / 3, contentMode: .fit) }
        }
        .clipShape(.rect(cornerRadius: max(side * 0.02, 3), style: .continuous))
        // A hairline keeps a white cover apart from a white page, and a black one from a black page.
        .overlay { RoundedRectangle(cornerRadius: max(side * 0.02, 3), style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5) }
        .accessibilityHidden(true)
        .task(id: item.opened) {
            image = await Cover.load(file, side: side * scale)
            isLoaded = true
        }
    }

    private var plain: some View {
        ZStack {
            Rectangle().fill(.quaternary.opacity(0.6))
            if side < 120 {
                Image(systemName: "text.alignleft").font(.system(size: side * 0.28)).foregroundStyle(.secondary)
            } else {
                VStack(spacing: side * 0.03) {
                    Text(item.title).font(.system(size: side * 0.075, weight: .semibold, design: .serif)).multilineTextAlignment(.center).lineLimit(6).minimumScaleFactor(0.6)
                    if let author = item.author { Text(author).font(.system(size: side * 0.042)).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.center) }
                }
                .padding(side * 0.07)
            }
        }
        .aspectRatio(2 / 3, contentMode: .fit)
    }
}

enum Cover {
    nonisolated(unsafe) private static let cache = NSCache<NSString, NSImage>() // thread-safe, says its documentation

    private static func key(_ file: URL, _ side: CGFloat) -> NSString { "\(file.lastPathComponent) \(Int(side))" as NSString }

    /// The cover at this size in pixels, decoded off the main thread.
    static func load(_ file: URL, side: CGFloat) async -> NSImage? {
        if let image = cache.object(forKey: key(file, side)) { return image }
        return await Task.detached(priority: .userInitiated) {
            guard let image = (try? Data(contentsOf: file)).flatMap({ cgImage($0, side: side) }).map({ NSImage(cgImage: $0, size: .zero) }) else { return nil }
            cache.setObject(image, forKey: key(file, side))
            return image
        }.value
    }

    static func forget() { cache.removeAllObjects() }

    static func cgImage(_ data: Data, side: CGFloat) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: side]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// The cover as it is kept: a JPEG at most `side` pixels long.
    static func jpeg(_ data: Data, side: CGFloat) -> Data? {
        cgImage(data, side: side).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) }
    }

    static func png(_ image: NSImage) -> Data? {
        image.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }
}
