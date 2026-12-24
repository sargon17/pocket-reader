import Foundation
import ImageIO
import ReaderCore
import UniformTypeIdentifiers

/// The pictures of a book as the library stores them: no side longer than 1600 px, with the pixel size
/// known, so the page view can reserve a figure's height without decoding the file.
enum Assets {
    static let longEdge = 1600

    /// Re-encodes what is too large and fills `width` and `height` of every figure. A figure whose file is not an
    /// image is dropped. Returns the files to store, by the names the figures now carry.
    static func prepare(_ structure: inout Structure, files: [String: Data]) -> [String: Data] {
        var stored: [String: (name: String, data: Data, width: Int, height: Int)] = [:]
        var out: [String: Data] = [:]
        structure.figures = structure.figures.compactMap { figure in
            var figure = figure
            if stored[figure.asset] == nil, let data = files[figure.asset], let result = fit(data, name: figure.asset) {
                stored[figure.asset] = result
                out[result.name] = result.data
            }
            guard let result = stored[figure.asset] else { return nil }
            figure.asset = result.name
            figure.width = result.width
            figure.height = result.height
            return figure
        }
        return out
    }

    /// The bytes to keep, their name, and their pixel size as shown (turned upright).
    static func fit(_ data: Data, name: String) -> (name: String, data: Data, width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let upright = orientation >= 5 ? (height, width) : (width, height)
        if max(width, height) <= longEdge, orientation == 1 { return (name, data, upright.0, upright.1) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longEdge, kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let alpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let type = alpha ? UTType.png : UTType.jpeg
        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(encoded, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let stem = (name as NSString).deletingPathExtension
        return ("\(stem).\(alpha ? "png" : "jpg")", encoded as Data, image.width, image.height)
    }
}
