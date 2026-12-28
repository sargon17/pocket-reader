import AppKit
import Foundation

/// The colour of the page. Auto follows the Mac; the others keep their colours day and night.
enum PageTheme: String, CaseIterable, Identifiable {
    case auto, light, paper, dark
    var id: Self { self }
    var label: String { rawValue.capitalized }
    /// The look the page's own colours are taken from, or nil for the Mac's.
    var appearance: NSAppearance? {
        switch self {
        case .auto: nil
        case .light, .paper: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
    var text: NSColor { self == .paper ? NSColor(srgbRed: 0.22, green: 0.17, blue: 0.11, alpha: 1) : .labelColor }
    var background: NSColor {
        switch self {
        case .auto: .paper
        case .light: .white
        case .paper: NSColor(srgbRed: 0.96, green: 0.93, blue: 0.86, alpha: 1)
        case .dark: .black
        }
    }
}

/// Typefaces for long reading that every Mac has.
enum PageFont: String, CaseIterable, Identifiable {
    case newYork, iowan, charter, georgia, palatino, sans
    var id: Self { self }
    var label: String {
        switch self {
        case .newYork: "New York"; case .iowan: "Iowan"; case .charter: "Charter"
        case .georgia: "Georgia"; case .palatino: "Palatino"; case .sans: "San Francisco"
        }
    }

    private var family: String? {
        switch self {
        case .iowan: "Iowan Old Style"; case .charter: "Charter"; case .georgia: "Georgia"; case .palatino: "Palatino"
        case .newYork, .sans: nil
        }
    }

    /// The face at `size`. `bold` is the bold of the typeface, `italic` the italic of the family.
    func font(size: CGFloat, bold: Bool = false, italic: Bool = false) -> NSFont {
        var traits: NSFontDescriptor.SymbolicTraits = []
        if italic { traits.insert(.italic) }
        guard let family else {
            var descriptor = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular).fontDescriptor
            if self == .newYork, let serif = descriptor.withDesign(.serif) { descriptor = serif }
            return NSFont(descriptor: traits.isEmpty ? descriptor : descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(traits)), size: size)
                ?? .systemFont(ofSize: size)
        }
        if bold { traits.insert(.bold) }
        let descriptor = NSFontDescriptor(fontAttributes: [.family: family]).withSymbolicTraits(traits)
        return NSFont(descriptor: descriptor, size: size) ?? .systemFont(ofSize: size)
    }
}

enum PageSpacing: String, CaseIterable, Identifiable {
    case tight, normal, loose
    var id: Self { self }
    var label: String { rawValue.capitalized }
    /// Space between lines, as a part of the text size.
    var factor: Double { switch self { case .tight: 0.22; case .normal: 0.4; case .loose: 0.65 } }
}

enum PageMargins: String, CaseIterable, Identifiable {
    case narrow, normal, wide
    var id: Self { self }
    var label: String { rawValue.capitalized }
    /// The widest the text column gets. A Mac window is wider than a page, so the margins set the column.
    var column: Double { switch self { case .narrow: 780; case .normal: 660; case .wide: 540 } }
}
