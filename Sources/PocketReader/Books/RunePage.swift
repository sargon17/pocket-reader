import AppKit
import PocketReaderUI
import ReaderCore
import SwiftUI

/// The page drawn by Rune (ui/src/page.rs): the whole book in a column, the word being read in the accent
/// colour, the rest shaded by distance, the word's line kept on the reading line. Same look and behaviour
/// as `PageView`, which stays for comparison (`-runePage NO`) and for builds without the Rust library.
struct RunePage: NSViewRepresentable {
    let reader: Reader
    let word: Token
    let textSize: Double
    let follows: Bool

    /// The Rune page, unless turned off with `defaults`/launch argument `runePage NO` or the app was built
    /// without the Rust library.
    static var isOn: Bool {
        let defaults = UserDefaults.standard
        return pr_ui_available() && (defaults.object(forKey: "runePage") == nil || defaults.bool(forKey: "runePage"))
    }

    func makeNSView(context: Context) -> RunePageView { RunePageView(reader: reader) }

    func updateNSView(_ view: RunePageView, context: Context) { view.update(word: word, textSize: textSize, follows: follows) }

    static func dismantleNSView(_ view: RunePageView, coordinator: ()) { view.stop() }
}

final class RunePageView: RuneView {
    private let reader: Reader
    private var word = Token(text: "", offset: 0, length: 0)
    private var textSize = 0.0
    private var follows = true
    private var sentence = 0..<0
    private var sentText = false

    init(reader: Reader) {
        self.reader = reader
        super.init(frame: .zero)
        setAccessibilityLabel("Text")
        setAccessibilityRole(.textArea)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private var book: Book { reader.book }

    override func attached() {
        guard let ui else { return }
        // New York, as the AppKit page's `.serif` design: Rune takes it from its file.
        let base = NSFont.systemFont(ofSize: 19)
        let serif = base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: 19) } ?? base
        if let url = CTFontCopyAttribute(serif as CTFont, kCTFontURLAttribute) as? URL, !pr_page_set_font(ui, url.path) {
            Log.info("rune: could not load \(url.path), the page uses the sans font")
        }
        style()
        push(force: true)
        if ProcessInfo.processInfo.environment["PR_SELFTEST"] != nil { selfTest() }
    }

    /// The spike's in-app check, without touching the real mouse (PR_SELFTEST=1): a click three lines
    /// under the reading line, a hand scroll, then "Back to the Word", each sent through this view's own
    /// event methods and logged, 6, 10 and 14 s after the book opens.
    private func selfTest() {
        func after(_ seconds: Double, _ step: @escaping @MainActor () -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated(step) }
        }
        after(6) { [self] in
            let point = CGPoint(x: bounds.midX - 40, y: (bounds.height * 0.42 + textSize * 1.6 * 3).rounded())
            let before = reader.word
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                                     windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                type == .leftMouseDown ? mouseDown(with: event) : mouseUp(with: event)
            }
            Log.info("selftest: click at \(point) in the page: word was \(before.offset) “\(before.text)”, now \(reader.word.offset) “\(reader.word.text)”")
        }
        after(10) { [self] in
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -240, wheel2: 0, wheel3: 0),
                  let event = NSEvent(cgEvent: cg) else { return }
            scrollWheel(with: event)
            Log.info("selftest: scrolled by hand, follows the word: \(reader.followsWord)")
        }
        after(14) { [self] in
            reader.followsWord = true
            Log.info("selftest: back to the word, follows the word: \(reader.followsWord)")
        }
    }

    override func appearanceChanged() { style() }

    func update(word: Token, textSize: Double, follows: Bool) {
        let restyle = textSize != self.textSize
        self.word = word
        self.textSize = textSize
        if restyle { style() }
        if follows != self.follows {
            self.follows = follows
            if let ui { pr_page_set_follows(ui, follows) }
        }
        push(force: false)
    }

    /// The text once, then the word and its sentence.
    private func push(force: Bool) {
        guard let ui, !book.paragraphs.isEmpty else { return }
        if !sentText {
            sentText = true
            frames.firstFrameSince = CACurrentMediaTime()
            var text = book.paragraphs.map(\.text).joined(separator: "\n")
            text.withUTF8 { pr_page_set_text(ui, $0.baseAddress, $0.count) }
        }
        let start = CACurrentMediaTime()
        if !sentence.contains(word.offset) { sentence = book.sentence(at: word.offset) }
        pr_page_set_word(ui, Int64(word.offset), Int64(word.length), Int64(sentence.lowerBound), Int64(sentence.upperBound))
        frames.recordPush(CACurrentMediaTime() - start)
        setNeedsFrame()
    }

    /// The text size and the colours, resolved for the current look.
    private func style() {
        guard let ui, textSize > 0 else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            pr_page_set_style(ui, Float(textSize), Self.color(.labelColor), Self.color(.spoken), Self.color(.textBackgroundColor))
        }
        setNeedsFrame()
    }

    private static func color(_ color: NSColor) -> PRColor {
        let c = color.usingColorSpace(.sRGB) ?? .black
        return PRColor(r: Float(c.redComponent), g: Float(c.greenComponent), b: Float(c.blueComponent), a: Float(c.alphaComponent))
    }

    override func event(_ kind: UInt32, _ a: Int64, _ b: Int64, _ text: String?) {
        if kind == PR_EVENT_WORD_CLICKED, a >= 0, Int(a) < book.length { reader.jump(to: Int(a)) }
    }

    /// Scrolling by hand stops the page from following the word, until "Back to the Word".
    override func scrollWheel(with event: NSEvent) {
        if reader.followsWord { reader.followsWord = false }
        if follows, let ui {
            follows = false
            pr_page_set_follows(ui, false)
        }
        super.scrollWheel(with: event)
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
}
