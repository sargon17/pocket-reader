import AppKit
import ImageIO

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
