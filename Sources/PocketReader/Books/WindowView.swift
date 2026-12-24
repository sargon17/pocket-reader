import AppKit
import Combine
import Observation
import PocketReaderUI
import ReaderCore

/// The whole content of the library window, drawn by Blood (ui/CONTRACT.md). The logic is in WindowController;
/// this view sends its state (at most once a frame) and the page, turns events and keys into commands, and
/// shows the native menus, the open panel and the sheets.
final class WindowView: CanvasView, WindowPresenter {
    let controller: WindowController
    private var books: Books { controller.books }
    private var settings: ReadingSettings { controller.settings }

    private var dirty = true
    private var lastJSON = Data()
    private var appChanges: AnyCancellable?

    /// What the page was last given: the book (Books.generation), the word, the size.
    private var pageBook: Int?
    private var pageWord: Token?
    private var pageSize = 0.0
    private var sentence = 0..<0
    /// The title bar Blood was last told about.
    private var sentTitleBar: (Float, Float)?

    private let access = Access()

    init(frame: NSRect, controller: WindowController? = nil) {
        self.controller = controller ?? WindowController()
        super.init(frame: frame)
        self.controller.presenter = self
        registerForDraggedTypes([.fileURL, .URL, .string])
        appChanges = self.controller.app.objectWillChange.sink { [weak self] _ in self?.changed() }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(keyChanged), name: name, object: nil)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Pocket Reader")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    // MARK: State

    func changed() {
        dirty = true
        setNeedsFrame()
    }

    override func attached() {
        guard let ui else { return }
        // New York, as the AppKit page's `.serif` design: Blood takes it from its file.
        let base = NSFont.systemFont(ofSize: 19)
        let serif = base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: 19) } ?? base
        if let url = CTFontCopyAttribute(serif as CTFont, kCTFontURLAttribute) as? URL, !pr_page_set_font(ui, url.path) {
            Log.info("ui: could not load \(url.path), the page uses the sans font")
        }
        changed()
    }

    /// The window became key or stopped being key: the chrome is held while it is not (willFrame).
    @objc private func keyChanged(_ note: Notification) {
        guard note.object as? NSWindow === window else { return }
        changed()
    }

    override func willFrame() {
        titleBarChanged()
        // Read before every frame, so the state is right when the chrome's timer runs out.
        if let window { controller.setWindowHeld(window.attachedSheet != nil || !window.isKeyWindow) }
        guard dirty, let ui else { return }
        dirty = false
        // A new book resets the panels first, so the state below already shows it.
        controller.react()
        // Whatever this reads is watched: the next change marks the state dirty again.
        let state = withObservationTracking { watchedState() } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.changed() } }
        }
        // The one "don't send it again" check: the same bytes as last time stay here.
        if let json = state.json(), json != lastJSON {
            lastJSON = json
            json.withUnsafeBytes { pr_ui_set_state(ui, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
        }
        pushPage()
        if window?.title != controller.title { window?.title = controller.title }
        accessState = state
    }

    /// The state the accessibility elements still have to follow, once Blood laid it out.
    private var accessState: WindowState?

    override func didFrame() {
        guard let state = accessState else { return }
        accessState = nil
        access.update(self, state: state)
    }

    /// Where Blood drew the control with this key in the last frame.
    func rect(_ key: String) -> CGRect? {
        guard let ui else { return nil }
        var r = PRRect()
        guard pr_ui_rect(ui, key, &r) else { return nil }
        return CGRect(x: CGFloat(r.x), y: CGFloat(r.y), width: CGFloat(r.width), height: CGFloat(r.height))
    }

    /// The state, also reading what goes to the page, so all of it is watched.
    private func watchedState() -> WindowState {
        if let reader = books.reader {
            _ = (reader.word, reader.book.paragraphs.count, settings.textSize)
        }
        _ = books.generation
        return controller.state()
    }

    /// The page, while it shows: its text once per book, then the size and the word. Whether it follows
    /// the word comes with the state (`reader.follows`).
    private func pushPage() {
        guard let ui, let reader = books.reader else { pageBook = nil; return }
        guard settings.look == .page, !reader.book.paragraphs.isEmpty else { return }
        let book = reader.book
        if pageBook != books.generation {
            pageBook = books.generation
            pageWord = nil
            sentence = 0..<0
            var text = book.paragraphs.map(\.text).joined(separator: "\n")
            text.withUTF8 { pr_page_set_text(ui, $0.baseAddress, $0.count) }
        }
        if pageSize != settings.textSize {
            pageSize = settings.textSize
            style()
        }
        let word = reader.word
        if pageWord != word {
            pageWord = word
            if !sentence.contains(word.offset) { sentence = book.sentence(at: word.offset) }
            pr_page_set_word(ui, Int64(word.offset), Int64(word.length), Int64(sentence.lowerBound), Int64(sentence.upperBound))
        }
    }

    override func appearanceChanged() { style() }

    /// The text size and the page's colours, resolved for the current look.
    /// Also with no book open: the chrome's colours (sidebar labels, empty state) are made from these.
    private func style() {
        guard let ui else { return }
        let size = pageSize > 0 ? pageSize : settings.textSize
        effectiveAppearance.performAsCurrentDrawingAppearance {
            pr_page_set_style(ui, Float(size), Self.color(.labelColor), Self.color(.spoken), Self.color(.textBackgroundColor))
        }
        setNeedsFrame()
    }

    private static func color(_ color: NSColor) -> PRColor {
        let c = color.usingColorSpace(.sRGB) ?? .black
        return PRColor(r: Float(c.redComponent), g: Float(c.greenComponent), b: Float(c.blueComponent), a: Float(c.alphaComponent))
    }

    // MARK: The title bar

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        changed() // the title bar and the accessibility frames follow the size (willFrame)
    }

    /// Where the traffic lights are, so Blood keeps that corner clear. Checked before every frame (a resize,
    /// full screen and the title bar all change it), sent only when it changed.
    private func titleBarChanged() {
        guard let ui, let window else { return }
        let height = max(window.frame.height - window.contentLayoutRect.height, 0)
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
        let width = buttons.filter { !$0.isHidden && $0.superview != nil }.map { $0.convert($0.bounds, to: nil).maxX }.max() ?? 0
        let bar = (Float(height.rounded(.up)), Float(width.rounded(.up)))
        if let sent = sentTitleBar, sent == bar { return }
        sentTitleBar = bar
        pr_ui_set_title_bar(ui, bar.0, bar.1)
    }

    // MARK: Events, keys, menus, panels

    override func event(_ kind: UInt32, _ a: Int64, _ b: Int64, _ text: String?) {
        guard let command = WindowCommand.event(kind, a, b, text) else { return Log.info("ui: unknown event \(kind)") }
        controller.perform(command)
        changed()
    }

    /// Keys, as in other players and readers. The rest go to Blood.
    override func keyDown(with event: NSEvent) {
        showChrome()
        guard !event.modifierFlags.contains(.command), let command = key(event) else { return super.keyDown(with: event) }
        perform(command, event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), window?.isKeyWindow == true, window?.attachedSheet == nil,
              let command = key(event) else { return super.performKeyEquivalent(with: event) }
        showChrome()
        perform(command, event)
        return true
    }

    /// A key: the reader's header and control bar show at once (focus while listening).
    private func showChrome() {
        guard let ui else { return }
        pr_ui_show_chrome(ui)
        setNeedsFrame()
    }

    /// A held key repeats only what makes sense to repeat: back, forward and the text size.
    private func perform(_ command: WindowCommand, _ event: NSEvent) {
        if event.isARepeat {
            switch command {
            case .back, .forward, .textStep: break
            default: return
            }
        }
        controller.perform(command)
    }

    /// Edit > Paste in the menu bar (the menu also takes ⌘V before the view does): add the clipboard as a text.
    @objc func paste(_ sender: Any?) { controller.perform(.paste) }

    private func key(_ event: NSEvent) -> WindowCommand? {
        WindowCommand.key(code: event.keyCode, characters: event.charactersIgnoringModifiers, modifiers: event.modifierFlags,
                          overlayOpen: controller.overlayOpen, selection: books.selection)
    }

    /// Menus, panels and alerts run their own event loop: never inside a window event (which comes from
    /// inside pr_ui_frame or an input call), always on the next turn of the main queue.
    private func later(_ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated(work) }
    }

    func showMenu(_ entries: [MenuEntry], at point: CGPoint) {
        later { [weak self] in
            guard let self, self.ui != nil else { return }
            let menu = MenuEntry.menu(entries) { [weak self] command in self?.controller.perform(command) }
            self.controller.holdingChrome { menu.popUp(positioning: nil, at: point, in: self) }
        }
    }

    func openFile() {
        later { [weak self] in self?.showOpenPanel() }
    }

    private func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Importer.types
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        let open = { (response: NSApplication.ModalResponse) in
            if response == .OK { self.books.open(panel.urls) }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: open) } else { open(panel.runModal()) }
    }

    func confirmDelete(_ item: LibraryItem) {
        later { [weak self] in self?.showDeleteAlert(item) }
    }

    private func showDeleteAlert(_ item: LibraryItem) {
        let alert = NSAlert()
        alert.messageText = "Delete “\(item.title)” and your place in it?"
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        let done = { [weak self] (response: NSApplication.ModalResponse) in
            if response == .alertFirstButtonReturn { self?.books.delete(item.id) }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: done) } else { done(alert.runModal()) }
    }

    // MARK: Dropping files and text

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let ok = Self.canRead(sender.draggingPasteboard)
        controller.setDropTarget(ok)
        return ok ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { controller.local.dropTarget ? .copy : [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { controller.setDropTarget(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { controller.setDropTarget(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        controller.setDropTarget(false)
        return Self.drop(sender.draggingPasteboard, into: books)
    }

    /// File URLs open as files; otherwise plain text is added as a pasted text (LibraryView.drop).
    static func drop(_ board: NSPasteboard, into books: Books) -> Bool {
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            books.open(urls)
            return true
        }
        if let link = (board.readObjects(forClasses: [NSURL.self]) as? [URL])?.first {
            books.addText(link.absoluteString)
            return true
        }
        if let text = board.string(forType: .string) {
            books.addText(text)
            return true
        }
        return false
    }

    static func canRead(_ board: NSPasteboard) -> Bool {
        board.canReadObject(forClasses: [NSURL.self]) || board.availableType(from: [.string]) != nil
    }

    // MARK: Accessibility

    override func accessibilityChildren() -> [Any]? { access.children }

    /// What VoiceOver can use over the drawn view: the main controls, as buttons that act, where Blood drew
    /// them (`pr_ui_rect`). A control Blood did not draw is left out.
    @MainActor final class Access {
        private(set) var children: [NSAccessibilityElement] = []
        private var elements: [String: Element] = [:]

        func update(_ view: WindowView, state: WindowState) {
            let controller = view.controller
            var list: [NSAccessibilityElement] = []
            func element(_ key: String, _ label: String, value: String? = nil, _ command: (CGRect) -> WindowCommand) {
                guard let frame = view.rect(key) else { return }
                let e = elements[key] ?? Element()
                elements[key] = e
                e.setAccessibilityParent(view)
                e.setAccessibilityRole(.button)
                e.setAccessibilityEnabled(true)
                if e.accessibilityLabel() != label { e.setAccessibilityLabel(label) }
                if (e.accessibilityValue() as? String) != value { e.setAccessibilityValue(value) }
                if e.accessibilityFrameInParentSpace() != frame { e.setAccessibilityFrameInParentSpace(frame) }
                let command = command(frame)
                e.press = { [weak controller] in controller?.perform(command) }
                list.append(e)
            }
            /// A native menu opens under its control, as a click on it does.
            func below(_ frame: CGRect) -> CGPoint { CGPoint(x: frame.minX, y: frame.maxY + 2) }
            element("sidebar-toggle", state.sidebarShown ? "Hide Sidebar" : "Show Sidebar") { _ in .toggleSidebar }
            element("paste", "Paste") { _ in .paste }
            element("open", "Open File…") { _ in .openFile }
            element("home", "Library", value: state.selection == nil ? "Selected" : nil) { _ in .select(nil) }
            for item in state.items {
                let label = [item.title, item.author, item.detail].compactMap { $0 }.joined(separator: ", ")
                element("row-" + item.id, label, value: state.selection == item.id ? "Selected" : nil) { _ in .select(UUID(uuidString: item.id)) }
            }
            if state.reader == nil, let next = state.items.first(where: { $0.progress > 0 && $0.progress < 1 }), let id = UUID(uuidString: next.id) {
                element("continue-play", "Play \(next.title)") { _ in .playItem(id) }
            }
            if let reader = state.reader {
                element("contents", "Contents", value: reader.pageLabel) { _ in .toggleContents }
                element("options", "Options") { .menu(PR_MENU_OPTIONS, below($0), nil) }
                element("voice", "Voice", value: reader.voiceOn ? "On" : "Off") { _ in .toggleVoice }
                element("back", "Back One Sentence") { _ in .back }
                element("play", reader.playing ? "Pause" : "Play") { _ in .togglePlay }
                element("forward", "Forward One Sentence") { _ in .forward }
                element("show", "Show", value: Look(rawValue: reader.look)?.label) { .menu(PR_MENU_SHOW, below($0), nil) }
                element("speed", "Speed", value: reader.speed) { .menu(PR_MENU_SPEED, below($0), nil) }
            }
            elements = elements.filter { _, e in list.contains { $0 === e } }
            if list.map(ObjectIdentifier.init) != children.map(ObjectIdentifier.init) {
                children = list
                NSAccessibility.post(element: view, notification: .layoutChanged)
            }
        }
    }

    final class Element: NSAccessibilityElement {
        var press: (@MainActor () -> Void)?
        override func accessibilityPerformPress() -> Bool {
            guard let press else { return false }
            MainActor.assumeIsolated(press)
            return true
        }
    }
}

extension NSColor {
    /// The word being read. Dark enough on white (5.2:1) and light enough on black (10:1). As on the iPhone.
    static let spoken = NSColor(name: "spoken") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 1, green: 0.62, blue: 0.04, alpha: 1) : NSColor(srgbRed: 0.76, green: 0.25, blue: 0.05, alpha: 1)
    }
}
