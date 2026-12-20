import AppKit
import ReaderCore
import SwiftUI

extension NSColor {
    /// The word being read. Dark enough on white (5.2:1) and light enough on black (10:1). As on the iPhone.
    static let spoken = NSColor(name: "spoken") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 1, green: 0.62, blue: 0.04, alpha: 1) : NSColor(srgbRed: 0.76, green: 0.25, blue: 0.05, alpha: 1)
    }
}

/// The whole text as a page that scrolls up while the word being read has the accent colour. AppKit with
/// TextKit 1, because its layout manager gives the place of any word and can draw each word in its own shade
/// without a new layout. Non-contiguous layout keeps a long book light.
struct PageView: NSViewRepresentable {
    let reader: Reader
    let word: Token
    let textSize: Double
    let follows: Bool

    func makeNSView(context: Context) -> PageScrollView { PageScrollView(reader: reader) }

    func updateNSView(_ view: PageScrollView, context: Context) { view.update(word: word, textSize: textSize, follows: follows) }
}

final class PageScrollView: NSScrollView {
    /// Where the line being read stays, from the top.
    static let readingLine = 0.42
    /// The longest line, for an easy read in a wide window.
    static let column: CGFloat = 660

    private let reader: Reader
    private let storage = NSTextStorage()
    private let shaded = ShadedLayout()
    private let container = NSTextContainer()
    private let text: PageTextView
    private var word = Token(text: "", offset: 0, length: 0)
    private var textSize = 0.0
    private var follows = true
    /// The sentence being read: what is left of it has the full colour.
    private var sentence = 0..<0
    private var loaded = false
    private var laidOutSize = CGSize.zero
    private var goal: CGFloat?

    init(reader: Reader) {
        self.reader = reader
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        shaded.allowsNonContiguousLayout = true
        shaded.addTextContainer(container)
        storage.addLayoutManager(shaded)
        text = PageTextView(frame: .zero, textContainer: container)
        super.init(frame: .zero)
        text.isEditable = false
        text.isSelectable = false
        text.drawsBackground = false
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.minSize = .zero
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        text.onClick = { [weak self] point in self?.clicked(point) }
        text.setAccessibilityLabel("Text")
        documentView = text
        hasVerticalScroller = true
        autohidesScrollers = true
        drawsBackground = false
        contentView.postsBoundsChangedNotifications = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private var book: Book { reader.book }

    // MARK: Measuring, for the comparison with the Rune page (PR_FRAME_LOG)

    private let frames = FrameStats()
    private var probe: CADisplayLink?

    /// With PR_FRAME_LOG set, a display link that only records how regularly the main thread gets its
    /// frames: the same intervals the Rune page records.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, probe == nil, ProcessInfo.processInfo.environment["PR_FRAME_LOG"] != nil else { return }
        let link = displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        probe = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard window != nil else { return link.invalidate() }
        frames.record(at: CACurrentMediaTime(), work: 0, cpu: 0, drew: true)
    }

    func update(word: Token, textSize: Double, follows: Bool) {
        let resized = textSize != self.textSize, followsAgain = follows && !self.follows
        let moved = word != self.word
        self.word = word
        self.follows = follows
        if !loaded, !book.paragraphs.isEmpty {
            loaded = true
            text.firstDraw = CACurrentMediaTime()
            storage.setAttributedString(NSAttributedString(string: book.paragraphs.map(\.text).joined(separator: "\n")))
        }
        if resized {
            self.textSize = textSize
            let base = NSFont.systemFont(ofSize: textSize)
            let font = base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: textSize) } ?? base
            let style = NSMutableParagraphStyle()
            style.lineSpacing = textSize * 0.4
            style.paragraphSpacing = textSize * 0.8
            storage.setAttributes([.font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: style], range: NSRange(location: 0, length: storage.length))
        }
        if moved || resized { shade() }
        guard bounds.height > 0, resized || moved || followsAgain else { return }
        place(animated: !resized)
    }

    override func layout() {
        super.layout()
        guard bounds.size != laidOutSize, bounds.height > 0 else { return }
        laidOutSize = bounds.size
        // Room for the first and the last line to reach the reading line, and a column of a good width.
        text.textContainerInset = NSSize(width: max((bounds.width - Self.column) / 2, 28), height: bounds.height * Self.readingLine)
        DispatchQueue.main.async { self.place(animated: false) }
    }

    /// Colours the text on screen for the current word.
    private func shade() {
        guard !book.paragraphs.isEmpty else { return }
        let isNew = !sentence.contains(word.offset)
        if isNew { sentence = book.sentence(at: word.offset) }
        shaded.word = NSRange(location: word.offset, length: word.length)
        shaded.sentence = sentence
        shaded.highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        // A new sentence comes up softly; from word to word the change is too small to need that.
        if isNew, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            text.wantsLayer = true
            text.layer?.add(fade, forKey: "shade")
        }
        text.setNeedsDisplay(text.visibleRect)
    }

    // MARK: Following the word

    /// Puts the line of the word on the reading line.
    private func place(animated: Bool) {
        guard !book.paragraphs.isEmpty, follows, bounds.height > 0 else { return }
        let glyphs = shaded.glyphRange(forCharacterRange: NSRange(location: word.offset, length: max(word.length, 1)), actualCharacterRange: nil)
        guard glyphs.length > 0 else { return }
        shaded.ensureLayout(forGlyphRange: glyphs)
        let line = shaded.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let y = line.midY + text.textContainerOrigin.y - contentView.bounds.height * Self.readingLine
        let target = NSPoint(x: 0, y: max(0, min(y, text.frame.height - contentView.bounds.height)))
        guard abs(target.y - (goal ?? contentView.bounds.origin.y)) > 2 else { return }
        goal = target.y
        let animated = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && window != nil
        guard animated else {
            contentView.setBoundsOrigin(target)
            reflectScrolledClipView(contentView)
            goal = nil
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            // Movement on screen: ease in and out, a little under the time between two lines read aloud.
            context.duration = 0.35
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.2, 1)
            contentView.animator().setBoundsOrigin(target)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reflectScrolledClipView(self.contentView)
                self.goal = nil
            }
        }
    }

    /// Scrolling by hand stops the page from following the word, until "Back to the word".
    override func scrollWheel(with event: NSEvent) {
        if reader.followsWord {
            goal = nil
            reader.followsWord = false
        }
        super.scrollWheel(with: event)
    }

    /// A click goes to that word.
    private func clicked(_ point: NSPoint) {
        guard !book.paragraphs.isEmpty else { return }
        let inContainer = NSPoint(x: point.x - text.textContainerOrigin.x, y: point.y - text.textContainerOrigin.y)
        var fraction: CGFloat = 0
        let index = shaded.characterIndex(for: inContainer, in: container, fractionOfDistanceBetweenInsertionPoints: &fraction)
        guard index < storage.length else { return }
        reader.jump(to: index)
    }
}

/// Text that only shows: a click reports its place, nothing is selected or edited.
private final class PageTextView: NSTextView {
    var onClick: (NSPoint) -> Void = { _ in }
    /// When the text was set, until the first draw reports how long it took (for the comparison).
    var firstDraw: CFTimeInterval?

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let firstDraw {
            Log.info("appkit: first frame \(Int((CACurrentMediaTime() - firstDraw) * 1000)) ms after the text")
            self.firstDraw = nil
        }
    }

    override func mouseDown(with event: NSEvent) { onClick(convert(event.locationInWindow, from: nil)) }
    override func resetCursorRects() { addCursorRect(visibleRect, cursor: .pointingHand) }
    override var acceptsFirstResponder: Bool { false }
}

/// Draws the word in the accent colour and the rest in shades of the text colour: the rest of its sentence at
/// full strength, every word already read darker, what comes next in between, both fading with the distance.
/// Only the drawing changes, never the shaded. The same rules as on the iPhone.
private final class ShadedLayout: NSLayoutManager {
    var word: NSRange?
    var sentence = 0..<0
    var highContrast = false
    private enum Ink: Equatable { case spoken, text(CGFloat) }
    private var ink = Ink.text(1)

    override func drawGlyphs(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        guard let word, let text = textStorage?.string as NSString? else { return super.drawGlyphs(forGlyphRange: glyphs, at: origin) }
        let all = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        // Stronger shades for people who ask the system for more contrast.
        let high = highContrast
        func inkFor(_ at: Int) -> Ink {
            if at >= word.location, at < word.location + word.length { return .spoken }
            let past = at < word.location
            if !past, sentence.contains(at) { return .text(1) }
            let distance = CGFloat(abs(at - word.location))
            let (near, far, reach): (CGFloat, CGFloat, CGFloat) = past ? (high ? 0.7 : 0.55, high ? 0.6 : 0.32, 220) : (high ? 0.9 : 0.8, high ? 0.7 : 0.5, 320)
            return .text(((far + (near - far) * exp(-distance / reach)) * 50).rounded() / 50)
        }
        // Words that look the same are drawn together.
        var start = all.location, at = start
        ink = inkFor(start)
        func flush(to end: Int) {
            guard end > start else { return }
            super.drawGlyphs(forGlyphRange: glyphRange(forCharacterRange: NSRange(location: start, length: end - start), actualCharacterRange: nil), at: origin)
            start = end
        }
        let breaks = CharacterSet.whitespacesAndNewlines
        while at < all.upperBound {
            let next = inkFor(at)
            if next != ink { flush(to: at); ink = next }
            let space = text.rangeOfCharacter(from: breaks, range: NSRange(location: at, length: all.upperBound - at))
            // A word may start or end without a space: "state-of-the-art" is read in three parts.
            at = [space.location == NSNotFound ? all.upperBound : space.upperBound, word.location, word.location + word.length].filter { $0 > at }.min()!
        }
        flush(to: all.upperBound)
    }

    override func showCGGlyphs(_ glyphs: UnsafePointer<CGGlyph>, positions: UnsafePointer<CGPoint>, count: Int, font: NSFont,
                               textMatrix: CGAffineTransform, attributes: [NSAttributedString.Key: Any] = [:], in context: CGContext) {
        context.saveGState()
        switch ink {
        case .spoken: context.setFillColor(NSColor.spoken.cgColor)
        case .text(let strength): context.setAlpha(strength)
        }
        super.showCGGlyphs(glyphs, positions: positions, count: count, font: font, textMatrix: textMatrix, attributes: attributes, in: context)
        context.restoreGState()
    }
}
