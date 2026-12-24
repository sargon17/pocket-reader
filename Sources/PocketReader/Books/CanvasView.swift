import AppKit
import PocketReaderUI
import QuartzCore

/// Hosts a drawn view (ui/) in AppKit: a `CAMetalLayer` Blood draws into, a display link that runs
/// only while Blood has something to show, and the pointer, scroll and key input Blood needs. Subclasses push
/// what to show through the `pr_*` calls once `ui` is there (`attached()`).
class CanvasView: NSView {
    private(set) var ui: OpaquePointer?
    private var link: CADisplayLink?
    private var wakeTimer: DispatchWorkItem?
    private let id: Int

    private static var nextID = 1
    private static var views: [Int: Weak] = [:]
    private struct Weak { weak var view: CanvasView? }

    override init(frame: NSRect) {
        id = Self.nextID
        Self.nextID += 1
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        Self.views[id] = Weak(view: self)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(accessibilityChanged), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.isOpaque = true
        return layer
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    /// Blood is ready: push what it shows.
    func attached() {}
    /// Something the user did, from Blood (`PR_EVENT_*`). `text` is the event's string, if any.
    func event(_ kind: UInt32, _ a: Int64, _ b: Int64, _ text: String?) {}
    /// Right before Blood steps a frame: the place to send state that changed since the last one.
    func willFrame() {}
    /// Right after a frame: what Blood laid out can be read (`pr_ui_rect`).
    func didFrame() {}

    // MARK: Life

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, ui == nil, Self.views[id] != nil, let layer = layer as? CAMetalLayer else { return }
        let scale = window?.backingScaleFactor ?? 2
        layer.contentsScale = scale
        let size = CGSize(width: max(bounds.width, 1), height: max(bounds.height, 1))
        let ctx = UnsafeMutableRawPointer(bitPattern: id)
        ui = pr_ui_create(Unmanaged.passUnretained(layer).toOpaque(), Float(size.width), Float(size.height), Float(scale), isDark, ctx, { ctx in
            let id = Int(bitPattern: ctx)
            DispatchQueue.main.async { MainActor.assumeIsolated { CanvasView.views[id]?.view?.setNeedsFrame() } }
        }, { ctx, kind, a, b, text in
            let id = Int(bitPattern: ctx)
            let string = text.map { String(cString: $0) }
            MainActor.assumeIsolated { CanvasView.views[id]?.view?.event(kind, a, b, string) }
        })
        guard ui != nil else { return }
        sentSize = (size, scale)
        accessibilityChanged()
        let link = displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        attached()
        setNeedsFrame()
    }

    /// Lets go of Blood for good: stops the display link (which holds the view), destroys the handle and
    /// forgets the view, so no wake or event reaches it. Call when the window closes; nothing in `deinit`
    /// touches Blood.
    func shutdown() {
        link?.invalidate()
        link = nil
        wakeTimer?.cancel()
        wakeTimer = nil
        if let ui { pr_ui_destroy(ui) }
        ui = nil
        Self.views[id] = nil
    }

    /// A frame was asked for while one ran (an event Blood sent made Swift change the state).
    private var wantsFrame = false

    /// Runs the display link until Blood is at rest.
    func setNeedsFrame() {
        wantsFrame = true
        link?.isPaused = false
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard ui != nil else { return }
        wantsFrame = false
        willFrame()
        guard let ui else { return }
        var wake = -1.0
        let flags = pr_ui_frame(ui, &wake)
        didFrame()
        // Not paused when the frame's own events asked for another: the new state would wait for the next input.
        guard flags & PR_FRAME_ANIMATING == 0, !wantsFrame else { return }
        link.isPaused = true
        wakeTimer?.cancel()
        if wake >= 0 {
            let work = DispatchWorkItem { [weak self] in self?.setNeedsFrame() }
            wakeTimer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + wake, execute: work)
        }
    }

    // MARK: Size and look

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        resized()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        (layer as? CAMetalLayer)?.contentsScale = window?.backingScaleFactor ?? 2
        resized()
    }

    /// What Blood was last told about the size, so the same size is not sent again.
    private var sentSize: (CGSize, CGFloat)?

    private func resized() {
        guard let ui, bounds.width > 0, bounds.height > 0 else { return }
        let scale = window?.backingScaleFactor ?? 2
        if let sent = sentSize, sent.0 == bounds.size, sent.1 == scale { return }
        sentSize = (bounds.size, scale)
        pr_ui_resize(ui, Float(bounds.width), Float(bounds.height), Float(scale))
        setNeedsFrame()
    }

    var isDark: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        accessibilityChanged()
    }

    /// Dark or light, and the accessibility display options.
    @objc func accessibilityChanged() {
        guard let ui else { return }
        let workspace = NSWorkspace.shared
        pr_ui_set_appearance(ui, isDark, workspace.accessibilityDisplayShouldReduceMotion, workspace.accessibilityDisplayShouldIncreaseContrast)
        appearanceChanged()
        setNeedsFrame()
    }

    /// The look changed: colours that come from AppKit go again.
    func appearanceChanged() {}

    // MARK: Input

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    private static func modifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        (flags.contains(.shift) ? PR_MOD_SHIFT : 0) | (flags.contains(.control) ? PR_MOD_CONTROL : 0)
            | (flags.contains(.option) ? PR_MOD_OPTION : 0) | (flags.contains(.command) ? PR_MOD_COMMAND : 0)
    }

    private static func phase(_ phase: NSEvent.Phase) -> UInt32 {
        if phase.contains(.began) || phase.contains(.mayBegin) { return PR_PHASE_BEGAN }
        if phase.contains(.ended) { return PR_PHASE_ENDED }
        if phase.contains(.cancelled) { return PR_PHASE_CANCELLED }
        if phase.contains(.changed) || phase.contains(.stationary) { return PR_PHASE_CHANGED }
        return PR_PHASE_NONE
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { pointer { pr_ui_pointer_move($0, Float(point(event).x), Float(point(event).y)) } }
    override func mouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { pointer { pr_ui_pointer_leave($0) } }
    override func mouseDown(with event: NSEvent) { pointer { pr_ui_pointer_down($0, Float(point(event).x), Float(point(event).y), 0) } }
    override func mouseUp(with event: NSEvent) { pointer { pr_ui_pointer_up($0, Float(point(event).x), Float(point(event).y), 0) } }
    override func rightMouseDown(with event: NSEvent) { pointer { pr_ui_pointer_down($0, Float(point(event).x), Float(point(event).y), 1) } }
    override func rightMouseUp(with event: NSEvent) { pointer { pr_ui_pointer_up($0, Float(point(event).x), Float(point(event).y), 1) } }

    override func scrollWheel(with event: NSEvent) {
        let at = point(event)
        pointer {
            pr_ui_scroll($0, Float(at.x), Float(at.y), Float(event.scrollingDeltaX), Float(event.scrollingDeltaY), event.hasPreciseScrollingDeltas,
                         Self.phase(event.phase), Self.phase(event.momentumPhase), Self.modifiers(event.modifierFlags))
        }
    }

    override func keyDown(with event: NSEvent) { key(event, down: true) }
    override func keyUp(with event: NSEvent) { key(event, down: false) }

    private func key(_ event: NSEvent, down: Bool) {
        guard let ui else { return }
        pr_ui_key(ui, down, event.keyCode, event.characters, Self.modifiers(event.modifierFlags))
        setNeedsFrame()
    }

    private func pointer(_ send: (OpaquePointer) -> Void) {
        guard let ui else { return }
        send(ui)
        setNeedsFrame()
        cursor()
    }

    private func cursor() {
        guard let ui else { return }
        switch pr_ui_cursor(ui) {
        case PR_CURSOR_POINTER: NSCursor.pointingHand.set()
        case PR_CURSOR_TEXT: NSCursor.iBeam.set()
        default: NSCursor.arrow.set()
        }
    }
}
