import AppKit
import PocketReaderUI
import QuartzCore

/// Hosts a Rune view (ui/, Rust) in AppKit: a `CAMetalLayer` Rune draws into, a display link that runs
/// only while Rune has something to show, and the pointer, scroll and key input Rune needs. Subclasses push
/// what to show through the `pr_*` calls once `ui` is there (`attached()`).
class RuneView: NSView {
    private(set) var ui: OpaquePointer?
    private var link: CADisplayLink?
    private var wakeTimer: DispatchWorkItem?
    private let id: Int
    let frames = FrameStats()

    private static var nextID = 1
    private static var views: [Int: Weak] = [:]
    private struct Weak { weak var view: RuneView? }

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

    deinit {
        if let ui { pr_ui_destroy(ui) }
        Self.views[id] = nil
    }

    override func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.isOpaque = true
        return layer
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    /// Rune is ready: push what it shows.
    func attached() {}
    /// Something the user did, from Rune (`PR_EVENT_*`). `text` is the event's string, if any.
    func event(_ kind: UInt32, _ a: Int64, _ b: Int64, _ text: String?) {}
    /// Right before Rune steps a frame: the place to send state that changed since the last one.
    func willFrame() {}

    // MARK: Life

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, ui == nil, let layer = layer as? CAMetalLayer else { return }
        let scale = window?.backingScaleFactor ?? 2
        layer.contentsScale = scale
        let size = CGSize(width: max(bounds.width, 1), height: max(bounds.height, 1))
        let ctx = UnsafeMutableRawPointer(bitPattern: id)
        ui = pr_ui_create(Unmanaged.passUnretained(layer).toOpaque(), Float(size.width), Float(size.height), Float(scale), isDark, ctx, { ctx in
            let id = Int(bitPattern: ctx)
            DispatchQueue.main.async { MainActor.assumeIsolated { RuneView.views[id]?.view?.setNeedsFrame() } }
        }, { ctx, kind, a, b, text in
            let id = Int(bitPattern: ctx)
            let string = text.map { String(cString: $0) }
            MainActor.assumeIsolated { RuneView.views[id]?.view?.event(kind, a, b, string) }
        })
        guard ui != nil else { return }
        accessibilityChanged()
        let link = displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        attached()
        setNeedsFrame()
    }

    /// Stops the display link, which holds the view: call when the view goes away for good.
    func stop() {
        link?.invalidate()
        link = nil
        wakeTimer?.cancel()
    }

    /// A frame was asked for while one ran (an event Rune sent made Swift change the state).
    private var wantsFrame = false

    /// Runs the display link until Rune is at rest.
    func setNeedsFrame() {
        wantsFrame = true
        link?.isPaused = false
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard ui != nil else { return }
        wantsFrame = false
        willFrame()
        guard let ui else { return }
        var wake = -1.0, cpu: UInt64 = 0
        let start = CACurrentMediaTime()
        let flags = pr_ui_frame(ui, &wake, &cpu)
        frames.record(at: start, work: CACurrentMediaTime() - start, cpu: Double(cpu) / 1e6, drew: flags & PR_FRAME_DREW != 0)
        // Not paused when the frame's own events asked for another: the new state would wait for the next input.
        guard flags & PR_FRAME_ANIMATING == 0, !wantsFrame else { return }
        link.isPaused = true
        frames.rest()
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

    private func resized() {
        guard let ui, bounds.width > 0, bounds.height > 0 else { return }
        pr_ui_resize(ui, Float(bounds.width), Float(bounds.height), Float(window?.backingScaleFactor ?? 2))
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

/// How long frames take, for the spike's measurements. Logs a summary after each stretch of frames;
/// with PR_FRAME_LOG set, also every frame to that file (seconds: start, interval, work, Rune's CPU).
@MainActor
final class FrameStats {
    private var last: CFTimeInterval?
    private var intervals: [Double] = []
    private var work: [Double] = []
    private var cpu: [Double] = []
    private var since: CFTimeInterval = 0
    private static let file: FileHandle? = ProcessInfo.processInfo.environment["PR_FRAME_LOG"].flatMap {
        FileManager.default.createFile(atPath: $0, contents: nil)
        return FileHandle(forWritingAtPath: $0)
    }
    /// Set by the page when it gets its text: the first frame after it is reported.
    var firstFrameSince: CFTimeInterval?

    func record(at start: CFTimeInterval, work seconds: Double, cpu cpuSeconds: Double, drew: Bool) {
        if let firstFrameSince, drew {
            Log.info("rune: first frame \(Int((start + seconds - firstFrameSince) * 1000)) ms after the text")
            self.firstFrameSince = nil
        }
        let interval = last.map { start - $0 } ?? 0
        if last != nil { intervals.append(interval) }
        if since == 0 { since = start }
        last = start
        work.append(seconds)
        cpu.append(cpuSeconds)
        Self.file?.write("\(start),\(interval),\(seconds),\(cpuSeconds),\(drew ? 1 : 0)\n".data(using: .utf8)!)
        if start - since > 10 { report() }
    }

    /// Time spent handing Rune a new word (outside the frame).
    func recordPush(_ seconds: Double) {
        Self.file?.write("push,\(CACurrentMediaTime()),\(seconds)\n".data(using: .utf8)!)
    }

    /// The display link stopped: the next frame starts a new stretch.
    func rest() {
        last = nil
        if work.count > 30 { report() }
    }

    private func report() {
        func ms(_ v: [Double], _ q: Double) -> String {
            guard !v.isEmpty else { return "-" }
            let s = v.sorted()
            return String(format: "%.2f", s[min(Int(Double(s.count - 1) * q), s.count - 1)] * 1000)
        }
        Log.info("rune: \(work.count) frames; interval p50 \(ms(intervals, 0.5)) p99 \(ms(intervals, 0.99)) max \(ms(intervals, 1)) ms; "
            + "work p50 \(ms(work, 0.5)) p99 \(ms(work, 0.99)) max \(ms(work, 1)) ms; rune cpu p50 \(ms(cpu, 0.5)) max \(ms(cpu, 1)) ms")
        intervals.removeAll(); work.removeAll(); cpu.removeAll(); since = 0
    }
}
