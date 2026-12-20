import AppKit
import Combine
import Observation
import PocketReaderUI
import ReaderCore

/// The whole content of the library window, drawn by Rune (ui/CONTRACT.md). Swift keeps the logic: this view
/// sends the state (at most once a frame) and the page, and turns what the user did into actions, native
/// menus, the open panel, sheets and keyboard shortcuts.
final class WindowView: RuneView {
    private let books = Books.shared
    private let settings = ReadingSettings.shared
    private let app = AppState.shared

    private var local = WindowViewState() { didSet { if local != oldValue { invalidate() } } }
    private var dirty = true
    private var lastJSON = Data()
    private var appChanges: AnyCancellable?

    /// What the page was last given.
    private var pageReader: ObjectIdentifier?
    private var pageWord: Token?
    private var pageSize = 0.0
    private var pageFollows: Bool?
    private var sentence = 0..<0

    /// What the reader last reacted to (as ReaderView's onChange did).
    private var openedReader: ObjectIdentifier?
    private var lastVoiceOn: Bool?
    private var lastLook: Look?
    private var lastRate: Float?

    private let access = Access()

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, .string])
        appChanges = app.objectWillChange.sink { [weak self] _ in self?.invalidate() }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Pocket Reader")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    // MARK: State

    private func invalidate() {
        dirty = true
        setNeedsFrame()
    }

    override func attached() {
        guard let ui else { return }
        // New York, as the AppKit page's `.serif` design: Rune takes it from its file.
        let base = NSFont.systemFont(ofSize: 19)
        let serif = base.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: 19) } ?? base
        if let url = CTFontCopyAttribute(serif as CTFont, kCTFontURLAttribute) as? URL, !pr_page_set_font(ui, url.path) {
            Log.info("rune: could not load \(url.path), the page uses the sans font")
        }
        titleBarChanged()
        invalidate()
    }

    override func willFrame() {
        guard dirty, let ui else { return }
        dirty = false
        // Whatever this reads is watched: the next change marks the state dirty again.
        let state = withObservationTracking { makeState() } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.invalidate() } }
        }
        react()
        let json = state.json()
        if json != lastJSON {
            lastJSON = json
            json.withUnsafeBytes { pr_ui_set_state(ui, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
        }
        pushPage()
        let title = books.reader?.item.title ?? "Pocket Reader"
        if window?.title != title { window?.title = title }
        access.update(self, state: state)
    }

    /// Reads everything the window shows, including what goes to the page, so all of it is watched.
    private func makeState() -> WindowState {
        if let reader = books.reader {
            _ = (reader.word, reader.book.paragraphs.count, reader.followsWord, settings.textSize)
        }
        _ = (settings.voiceOn, settings.look, settings.rate)
        return WindowState.make(library: books.library, selection: books.selection, reader: books.reader, importing: books.isImporting,
                                settings: settings, view: local, credits: CreditsView.text)
    }

    /// What ReaderView did when its reader appeared or a setting changed.
    private func react() {
        let reader = books.reader
        let id = reader.map(ObjectIdentifier.init)
        if id != openedReader {
            openedReader = id
            local.contentsOpen = false
            local.scrubbing = nil
            pageReader = nil
            pageWord = nil
            if let reader { Task { await reader.open() } }
        }
        if let last = lastVoiceOn, last != settings.voiceOn { reader?.restart() }
        if let last = lastLook, last != settings.look { reader?.keepAwake() }
        if let last = lastRate, last != settings.rate { reader?.rateChanged() }
        lastVoiceOn = settings.voiceOn
        lastLook = settings.look
        lastRate = settings.rate
    }

    /// The page, while it shows: its text once per book, then the size, the follow mode and the word.
    private func pushPage() {
        guard let ui, let reader = books.reader, settings.look == .page, !reader.book.paragraphs.isEmpty else { return }
        let book = reader.book
        if pageReader != ObjectIdentifier(reader) {
            pageReader = ObjectIdentifier(reader)
            pageWord = nil
            pageFollows = nil
            sentence = 0..<0
            frames.firstFrameSince = CACurrentMediaTime()
            var text = book.paragraphs.map(\.text).joined(separator: "\n")
            text.withUTF8 { pr_page_set_text(ui, $0.baseAddress, $0.count) }
        }
        if pageSize != settings.textSize {
            pageSize = settings.textSize
            style()
        }
        if pageFollows != reader.followsWord {
            pageFollows = reader.followsWord
            pr_page_set_follows(ui, reader.followsWord)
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
    private func style() {
        guard let ui, pageSize > 0 else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            pr_page_set_style(ui, Float(pageSize), Self.color(.labelColor), Self.color(.spoken), Self.color(.textBackgroundColor))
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
        titleBarChanged()
        invalidate() // the accessibility frames follow the size
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        titleBarChanged()
    }

    /// Where the traffic lights are, so Rune keeps that corner clear.
    func titleBarChanged() {
        guard let ui, let window else { return }
        let height = max(window.frame.height - window.contentLayoutRect.height, 0)
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
        let visible = buttons.filter { !$0.isHidden && $0.superview != nil }
        let width = visible.map { $0.convert($0.bounds, to: nil).maxX }.max() ?? 0
        pr_ui_set_title_bar(ui, Float(height.rounded(.up)), Float(width.rounded(.up)))
        setNeedsFrame()
    }

    // MARK: Events

    override func event(_ kind: UInt32, _ a: Int64, _ b: Int64, _ text: String?) {
        let reader = books.reader
        switch kind {
        case PR_EVENT_WORD_CLICKED:
            if let reader, a >= 0, Int(a) < reader.book.length { reader.jump(to: Int(a)) }
        case PR_EVENT_SELECT:
            books.selection = text.flatMap(UUID.init(uuidString:))
        case PR_EVENT_PASTE: books.paste()
        case PR_EVENT_OPEN_FILE: openFile()
        case PR_EVENT_TOGGLE_PLAY: reader?.toggle()
        case PR_EVENT_BACK: reader?.back()
        case PR_EVENT_FORWARD: reader?.forward()
        case PR_EVENT_VOICE: settings.voiceOn.toggle()
        case PR_EVENT_SCRUB:
            let place = min(max(Double(a) / 1_000_000, 0), 1)
            if b == 0 {
                local.scrubbing = place
            } else {
                local.scrubbing = nil
                if let reader { reader.jump(to: Int(place * Double(reader.book.length))) }
            }
        case PR_EVENT_SCROLLED: if reader?.followsWord == true { reader?.followsWord = false }
        case PR_EVENT_BACK_TO_WORD: reader?.followsWord = true
        case PR_EVENT_MENU:
            menu(UInt32(truncatingIfNeeded: a), at: CGPoint(x: CGFloat(Int32(truncatingIfNeeded: b >> 32)), y: CGFloat(Int32(truncatingIfNeeded: b))), id: text)
        case PR_EVENT_CONTENTS: if reader != nil { local.contentsOpen.toggle() }
        case PR_EVENT_CHAPTER:
            if let reader, reader.chapters.indices.contains(Int(a)) {
                reader.jump(to: reader.chapters[Int(a)].start)
                local.contentsOpen = false
            }
        case PR_EVENT_DISMISS:
            local.contentsOpen = false
            local.creditsOpen = false
        case PR_EVENT_DISMISS_NOTICE: reader?.message = nil
        default: Log.info("rune: unknown event \(kind)")
        }
        invalidate()
    }

    // MARK: Menus

    private func menu(_ kind: UInt32, at point: CGPoint, id: String?) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        switch kind {
        case PR_MENU_SPEED: speedItems(menu)
        case PR_MENU_SHOW: showItems(menu)
        case PR_MENU_OPTIONS: optionItems(menu)
        case PR_MENU_ROW:
            guard let item = id.flatMap(UUID.init(uuidString:)).flatMap(books.library.item) else { return }
            menu.addItem(Action("Delete…") { [weak self] in self?.confirmDelete(item) })
        case PR_MENU_BACK:
            guard let chapter = books.reader?.previousChapter else { return }
            menu.addItem(Action("Previous Chapter: \(chapter.title)") { [weak self] in self?.books.reader?.jump(to: chapter.start) })
        case PR_MENU_FORWARD:
            guard let chapter = books.reader?.nextChapter else { return }
            menu.addItem(Action("Next Chapter: \(chapter.title)") { [weak self] in self?.books.reader?.jump(to: chapter.start) })
        default: return
        }
        menu.popUp(positioning: nil, at: point, in: self)
    }

    /// The voice has a speed, words without the voice have a pace.
    private func speedItems(_ menu: NSMenu) {
        if settings.voiceOn {
            for rate in ReadingSettings.rates {
                menu.addItem(Action(WindowState.times(rate), checked: settings.rate == rate) { [weak self] in self?.settings.rate = rate })
            }
        } else {
            for pace in ReadingSettings.paces {
                menu.addItem(Action("\(Int(pace)) words a minute", checked: settings.pace == pace) { [weak self] in self?.settings.pace = pace })
            }
        }
    }

    private func showItems(_ menu: NSMenu) {
        for (i, look) in Look.allCases.enumerated() {
            let item = Action(look.label, checked: settings.look == look) { [weak self] in self?.settings.look = look }
            item.image = NSImage(systemSymbolName: look.symbol, accessibilityDescription: nil)
            item.keyEquivalent = "\(i + 1)"
            item.keyEquivalentModifierMask = .command
            menu.addItem(item)
        }
    }

    private func optionItems(_ menu: NSMenu) {
        let voices = NSMenu()
        let current = settings.systemVoice ? Self.systemVoice : app.voice
        for voice in app.voices.voices {
            voices.addItem(Action("\(voice.name) · \(app.voices.availability(of: voice).label)", checked: current == voice.id) { [weak self] in self?.pick(voice.id) })
        }
        voices.addItem(.separator())
        voices.addItem(Action("Mac Voice", checked: current == Self.systemVoice) { [weak self] in self?.pick(Self.systemVoice) })
        let voice = NSMenuItem(title: "Voice", action: nil, keyEquivalent: "")
        voice.submenu = voices
        menu.addItem(voice)

        let sizes = NSMenu()
        for size in ReadingSettings.sizes {
            sizes.addItem(Action("\(Int(size)) pt", checked: settings.textSize == size) { [weak self] in self?.settings.textSize = size })
        }
        let size = NSMenuItem(title: "Text Size", action: nil, keyEquivalent: "")
        size.submenu = sizes
        menu.addItem(size)

        menu.addItem(.separator())
        menu.addItem(Action("Credits…") { [weak self] in self?.local.creditsOpen = true })
    }

    private static let systemVoice = "system"

    /// A Pocket TTS voice that is not on this Mac downloads; Michael reads until it is here.
    private func pick(_ id: String) {
        if id == Self.systemVoice {
            settings.systemVoice = true
        } else {
            settings.systemVoice = false
            app.selectVoice(id)
        }
        books.reader?.restart()
    }

    private func size(_ step: Int) {
        let sizes = ReadingSettings.sizes, i = sizes.lastIndex(notAfter: settings.textSize) { $0 }
        settings.textSize = sizes[min(max(i + step, 0), sizes.count - 1)]
    }

    // MARK: Panels and sheets

    func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Importer.types
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        let open = { (response: NSApplication.ModalResponse) in
            if response == .OK { Books.shared.open(panel.urls) }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: open) } else { open(panel.runModal()) }
    }

    func confirmDelete(_ item: LibraryItem) {
        let alert = NSAlert()
        alert.messageText = "Delete “\(item.title)” and your place in it?"
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        let done = { [weak self] (response: NSApplication.ModalResponse) in
            if response == .alertFirstButtonReturn { self?.books.delete(item.id) }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: done) } else { done(alert.runModal()) }
    }

    // MARK: Keys

    private static func plain(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
    }

    /// Keys, as in other players and readers (ReaderView.shortcuts and LibraryView). The rest go to Rune.
    override func keyDown(with event: NSEvent) {
        if handle(event) { return }
        super.keyDown(with: event)
    }

    private func handle(_ event: NSEvent) -> Bool {
        let reader = books.reader
        switch (Int(event.keyCode), Self.plain(event)) {
        case (53, _) where local.contentsOpen || local.creditsOpen: // Esc
            local.contentsOpen = false
            local.creditsOpen = false
        case (49, true): reader?.toggle() // Space
        case (123, true): reader?.back() // ←
        case (124, true): reader?.forward() // →
        case (51, true), (117, true): // Delete, forward delete
            guard let item = books.selection.flatMap(books.library.item) else { return false }
            confirmDelete(item)
        default:
            guard Self.plain(event), event.charactersIgnoringModifiers?.lowercased() == "m" else { return false }
            settings.voiceOn.toggle()
        }
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags.subtracting(.shift) == .command, window?.isKeyWindow == true, window?.attachedSheet == nil,
              let key = event.charactersIgnoringModifiers else { return super.performKeyEquivalent(with: event) }
        let reader = books.reader
        switch key {
        case "v": books.paste()
        case "o": openFile()
        case "t" where reader != nil: local.contentsOpen.toggle()
        case "[" where reader != nil: if let c = reader?.previousChapter { reader?.jump(to: c.start) }
        case "]" where reader != nil: if let c = reader?.nextChapter { reader?.jump(to: c.start) }
        case "+", "=": size(1)
        case "-": size(-1)
        case "1": settings.look = .page
        case "2": settings.look = .word
        case "3": settings.look = .cover
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    // MARK: Dropping files and text

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let ok = Self.canRead(sender.draggingPasteboard)
        local.dropTarget = ok
        return ok ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { local.dropTarget ? .copy : [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { local.dropTarget = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { local.dropTarget = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        local.dropTarget = false
        let board = sender.draggingPasteboard
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            books.open(urls)
            return true
        }
        if let text = board.string(forType: .string) {
            books.add { try Importer.paste(text) }
            return true
        }
        return false
    }

    private static func canRead(_ board: NSPasteboard) -> Bool {
        board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) || board.availableType(from: [.string]) != nil
    }

    // MARK: Accessibility

    override func accessibilityChildren() -> [Any]? { access.children }

    /// What VoiceOver can use over the Rune view: the main controls, as buttons that act. Their frames are
    /// where Rune puts them (ui/CONTRACT.md layout), give or take a few points: Rune does not report them.
    @MainActor final class Access {
        private(set) var children: [NSAccessibilityElement] = []
        private var elements: [String: Element] = [:]

        func update(_ view: WindowView, state: WindowState) {
            let bounds = view.bounds
            let sidebar: CGFloat = bounds.width < 860 ? 220 : 260
            var list: [NSAccessibilityElement] = []
            func element(_ key: String, _ label: String, value: String? = nil, frame: CGRect, press: @escaping @MainActor () -> Void) {
                let e = elements[key] ?? Element()
                elements[key] = e
                e.setAccessibilityParent(view)
                e.setAccessibilityRole(.button)
                e.setAccessibilityLabel(label)
                e.setAccessibilityValue(value)
                e.setAccessibilityFrameInParentSpace(frame)
                e.press = press
                list.append(e)
            }
            let top: CGFloat = 52
            element("paste", "Paste", frame: CGRect(x: sidebar - 80, y: 8, width: 36, height: 36)) { [weak view] in view?.books.paste() }
            element("open", "Open File…", frame: CGRect(x: sidebar - 40, y: 8, width: 36, height: 36)) { [weak view] in view?.openFile() }
            for (i, item) in state.items.enumerated() {
                let label = [item.title, item.author, item.detail].compactMap { $0 }.joined(separator: ", ")
                element("row." + item.id, label, value: state.selection == item.id ? "Selected" : nil,
                        frame: CGRect(x: 0, y: top + CGFloat(i) * 64, width: sidebar, height: 64)) { [weak view] in
                    view?.books.selection = UUID(uuidString: item.id)
                }
            }
            if let reader = state.reader {
                let mid = sidebar + (bounds.width - sidebar) / 2, y = bounds.height - 40
                func at(_ dx: CGFloat, _ side: CGFloat = 28) -> CGRect { CGRect(x: mid + dx - side / 2, y: y - side / 2, width: side, height: side) }
                element("voice", "Voice", value: reader.voiceOn ? "On" : "Off", frame: at(-96)) { [weak view] in view?.settings.voiceOn.toggle() }
                element("back", "Back One Sentence", frame: at(-48)) { [weak view] in view?.books.reader?.back() }
                element("play", reader.playing ? "Pause" : "Play", frame: at(0, 36)) { [weak view] in view?.books.reader?.toggle() }
                element("forward", "Forward One Sentence", frame: at(48)) { [weak view] in view?.books.reader?.forward() }
                element("show", "Show", value: Look(rawValue: reader.look)?.label, frame: at(96)) { [weak view] in
                    view?.menu(PR_MENU_SHOW, at: CGPoint(x: mid + 96, y: y - 140), id: nil)
                }
                element("speed", "Speed", value: reader.speed, frame: CGRect(x: bounds.width - 200, y: y - 12, width: 60, height: 24)) { [weak view] in
                    view?.menu(PR_MENU_SPEED, at: CGPoint(x: bounds.width - 200, y: y - 200), id: nil)
                }
                element("contents", "Contents", value: reader.pageLabel, frame: CGRect(x: bounds.width - 88, y: 8, width: 36, height: 36)) { [weak view] in
                    view?.local.contentsOpen.toggle()
                }
                element("options", "Options", frame: CGRect(x: bounds.width - 48, y: 8, width: 36, height: 36)) { [weak view] in
                    view?.menu(PR_MENU_OPTIONS, at: CGPoint(x: bounds.width - 220, y: 44), id: nil)
                }
            }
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

/// A menu item that runs a closure.
final class Action: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, checked: Bool = false, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        state = checked ? .on : .off
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { run() }
}
