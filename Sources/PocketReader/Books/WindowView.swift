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
    private var pageRevision = 0
    /// The look of the page Blood was last told about.
    private struct PageStyle: Equatable {
        var size: Double, theme: PageTheme, font: PageFont, spacing: PageSpacing, margins: PageMargins
        @MainActor init(_ settings: ReadingSettings) {
            (size, theme, font) = (settings.textSize, settings.theme, settings.font)
            (spacing, margins) = (settings.spacing, settings.margins)
        }
    }
    private var pageStyle: PageStyle?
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
        pageStyle = nil
        style()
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
        if let window { controller.setWindowHeld(window.attachedSheet != nil || !window.isKeyWindow || NSWorkspace.shared.isVoiceOverEnabled) }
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
            _ = (reader.word, reader.book.paragraphs.count, reader.pageRevision)
        }
        _ = PageStyle(settings)
        _ = books.generation
        return controller.state()
    }

    /// The page, while it shows: its text once per book, then the size and the word. Whether it follows
    /// the word comes with the state (`reader.follows`).
    private func pushPage() {
        if pageStyle != PageStyle(settings) { style() }
        guard let ui, let reader = books.reader else { pageBook = nil; return }
        guard settings.look == .page, !reader.book.paragraphs.isEmpty else { return }
        let book = reader.book
        if pageBook != books.generation {
            pageBook = books.generation
            pageWord = nil
            sentence = 0..<0
            var text = book.paragraphs.map(\.text).joined(separator: "\n")
            text.withUTF8 { pr_page_set_text(ui, $0.baseAddress, $0.count) }
            pageRevision = -1
        }
        if pageRevision != reader.pageRevision {
            pageRevision = reader.pageRevision
            if let structure = controller.pageStructure(), let json = try? JSONEncoder().encode(structure) {
                json.withUnsafeBytes { pr_page_set_structure(ui, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
            }
        }
        let word = reader.word
        if pageWord != word {
            pageWord = word
            if !sentence.contains(word.offset) { sentence = book.sentence(at: word.offset) }
            pr_page_set_word(ui, Int64(word.offset), Int64(word.length), Int64(sentence.lowerBound), Int64(sentence.upperBound))
        }
    }

    override func appearanceChanged() { style() }

    /// The colours of the window for the current look, and the page's typeface, measures and own colours.
    private func style() {
        guard let ui else { return }
        let next = PageStyle(settings)
        if pageStyle?.font != next.font { setFonts(next.font) }
        pageStyle = next
        effectiveAppearance.performAsCurrentDrawingAppearance {
            pr_ui_set_colors(ui, Self.color(.labelColor), Self.color(.spoken), Self.color(.paper))
        }
        let look = next.theme.appearance ?? effectiveAppearance
        let dark = look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        look.performAsCurrentDrawingAppearance {
            pr_page_set_style(ui, Float(next.size), Float(next.spacing.factor), Float(next.margins.column), dark,
                              Self.color(next.theme.text), Self.color(.spoken), Self.color(next.theme.background))
        }
        setNeedsFrame()
    }

    /// The system's own typefaces have no name to ask for: New York's regular and both italics come from their
    /// files, its semibold from the family. Their bold italic can't be reached and is set in the italic.
    private func setFonts(_ font: PageFont) {
        guard let ui else { return }
        func file(italic: Bool) -> String? { (CTFontCopyAttribute(font.font(size: 19, italic: italic) as CTFont, kCTFontURLAttribute) as? URL)?.path }
        func name(bold: Bool, italic: Bool) -> String { font.font(size: 19, bold: bold, italic: italic).fontName }
        let ok = switch font {
        case .newYork: pr_page_set_fonts(ui, file(italic: false), ".New York", file(italic: true), file(italic: true))
        case .sans: pr_page_set_fonts(ui, nil, nil, file(italic: true), file(italic: true))
        default: pr_page_set_fonts(ui, name(bold: false, italic: false), name(bold: true, italic: false), name(bold: false, italic: true), name(bold: true, italic: true))
        }
        if !ok { Log.info("ui: \(font.label) was not found, the page uses the sans font") }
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

    func showSync(_ sync: Sync) {
        later { [weak self] in
            guard let window = self?.window, window.attachedSheet == nil else { return }
            var sheet: NSWindow?
            sheet = SyncSheet.window(sync) { [weak window] in
                if let sheet { window?.endSheet(sheet) }
                sheet = nil
            }
            if let sheet { window.beginSheet(sheet) }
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

    func showNote(_ note: Note, at point: CGPoint) {
        later { [weak self] in
            guard let self, self.window != nil else { return }
            NotePopover.show(note, at: point, in: self, settings: self.settings)
        }
    }

    func showPicture(_ url: URL, title: String?) {
        later { PictureViewer.shared.show(url, title: title) }
    }

    func pictureReady(_ index: Int, _ url: URL) {
        guard let ui else { return }
        pr_page_figure(ui, Int64(index), FileManager.default.fileExists(atPath: url.path) ? url.path : nil)
        setNeedsFrame()
    }

    private func showDeleteAlert(_ item: LibraryItem) {
        let alert = NSAlert()
        alert.messageText = "Delete “\(item.title)” and your place in it?"
        if books.sync?.signedIn == true { alert.informativeText = "It is deleted from all your devices." }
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
            func element(_ key: String, _ label: String, value: String? = nil, role: NSAccessibility.Role = .button, _ command: (CGRect) -> WindowCommand?) {
                guard let frame = view.rect(key) else { return }
                let e = elements[key] ?? Element()
                elements[key] = e
                e.setAccessibilityParent(view)
                e.setAccessibilityRole(role)
                e.setAccessibilityEnabled(true)
                if e.accessibilityLabel() != label { e.setAccessibilityLabel(label) }
                if (e.accessibilityValue() as? String) != value { e.setAccessibilityValue(value) }
                if e.accessibilityFrameInParentSpace() != frame { e.setAccessibilityFrameInParentSpace(frame) }
                let command = command(frame)
                e.press = command.map { command in { [weak controller] in controller?.perform(command) } }
                list.append(e)
            }
            element("sidebar-toggle", state.sidebarShown ? "Hide Sidebar" : "Show Sidebar") { _ in .toggleSidebar }
            element("paste", "Paste") { _ in .paste }
            element("open", "Open File…") { _ in .openFile }
            element("home", "Library", value: state.selection == nil ? "Selected" : nil) { _ in .select(nil) }
            for item in state.items {
                let label = [item.title, item.author, item.detail].compactMap { $0 }.joined(separator: ", ")
                element("row-" + item.id, label, value: state.selection == item.id ? "Selected" : nil) { _ in .select(UUID(uuidString: item.id)) }
            }
            if let sync = state.sync { element("sync", "Sync", value: sync.label) { _ in .sync } }
            if let home = state.home { page(home) }
            /// The library's page: its sections, and the texts, links or numbers of the one that shows.
            func page(_ home: HomeState) {
                for section in HomeSection.allCases {
                    element("section-" + section.rawValue, section.rawValue.capitalized, value: home.section == section.rawValue ? "Selected" : nil) { _ in .section(section) }
                }
                if let line = home.queueLine { element("queue-line", line) { _ in .section(.articles) } }
                if home.section == HomeSection.books.rawValue, let next = state.items.first(where: { !$0.article && $0.progress > 0 && $0.progress < 1 }),
                   let id = UUID(uuidString: next.id) {
                    element("continue-play", "Play \(next.title)", value: next.detail) { _ in .playItem(id) }
                }
                if home.section == HomeSection.articles.rawValue {
                    for (i, filter) in ArticleFilter.allCases.enumerated() {
                        element("filter-\(i)", filter.rawValue, value: home.filter == i ? "Selected" : nil) { _ in .filter(filter) }
                    }
                    for entry in home.queue where entry.failed {
                        guard let id = UUID(uuidString: entry.id) else { continue }
                        element("retry-" + entry.id, "Retry \(entry.host)", value: entry.note) { _ in .retryArticle(id) }
                        element("remove-" + entry.id, "Remove \(entry.host)") { _ in .removeArticle(id) }
                    }
                }
                for item in state.items where item.article == (home.section == HomeSection.articles.rawValue) && item.shown {
                    let label = [item.title, item.publisher ?? item.author].compactMap { $0 }.joined(separator: ", ")
                    element("tile-" + item.id, label, value: item.line ?? item.detail) { _ in .select(UUID(uuidString: item.id)) }
                }
                if let stats = home.stats { numbers(stats) }
            }
            func numbers(_ stats: StatsState) {
                func said(_ list: [WindowState.Number]) -> String { list.map { "\($0.label): \($0.value)" }.joined(separator: ", ") }
                element("stats-today", "\(stats.minutes) \(stats.minutesLabel), \(said(stats.facts))", role: .staticText) { _ in nil }
                guard stats.empty == nil else { return }
                for (i, period) in Period.allCases.enumerated() {
                    element("period-\(i)", stats.periods[i], value: stats.period == i ? "Selected" : nil) { _ in .statsPeriod(period) }
                }
                if stats.canBack { element("stats-earlier", "Earlier") { _ in .statsStep(-1) } }
                if stats.canForward { element("stats-later", "Later") { _ in .statsStep(1) } }
                for (i, bar) in stats.bars.enumerated() { element("bar-\(i)", bar.title, value: bar.spoken) { _ in .statsBar(i) } }
                element("stats-totals", "\(stats.range). \(said(stats.totals))", role: .staticText) { _ in nil }
                element("stats-texts", stats.texts.isEmpty ? stats.textsEmpty : said(stats.texts), role: .staticText) { _ in nil }
                element("stats-all", "All time. \(said(stats.all))", role: .staticText) { _ in nil }
            }
            if let reader = state.reader {
                // The paragraph being read, as text.
                if let open = view.books.reader, !open.book.paragraphs.isEmpty {
                    element("page", open.book.paragraphs[open.book.paragraph(at: open.word.offset)].text, role: .staticText) { _ in nil }
                }
                element("contents", "Contents", value: reader.pageLabel) { _ in .toggleContents }
                if reader.missingImages {
                    element("retry-images", "Article images unavailable. Retry download") { _ in .retryImages }
                }
                element("voice", "Voice", value: reader.voiceOn ? "On" : "Off") { _ in .toggleVoice }
                element("back", "Back One Sentence") { _ in .back }
                element("play", reader.playing ? "Pause" : "Play") { _ in .togglePlay }
                element("forward", "Forward One Sentence") { _ in .forward }
                element("speed", "Speed", value: reader.speed) { _ in .panel(.speed) }
                element("panel", "Reading Options") { _ in .panel(.menu) }
                if let shown = reader.panel { panel(shown) }
            }
            /// The reading panel: its menu, or the way back and the options of a section.
            func panel(_ panel: ReadingPanel) {
                if panel.section != .menu { element("panel-back", "Back", value: panel.title) { _ in .panel(.menu) } }
                for (i, entry) in panel.entries.enumerated() {
                    element("panel-entry-\(i)", entry.label, value: entry.value) { _ in ReadingPanel.Section(rawValue: i + 1).map { .panel($0) } }
                }
                for (i, tab) in panel.tabs.enumerated() {
                    element("panel-tab-\(i)", "\(tab) Voices", value: panel.tab == i ? "Selected" : nil) { _ in .panelTab(i) }
                }
                for (g, group) in panel.groups.enumerated() {
                    for (i, option) in group.options.enumerated() {
                        let label = [group.title, option.label].filter { !$0.isEmpty }.joined(separator: " ")
                        let value = [option.chosen ? "Selected" : nil, option.mark.map { $0 == .busy ? "Downloading" : "Not downloaded" }].compactMap { $0 }
                        element("panel-option-\(g)-\(i)", label, value: value.isEmpty ? nil : value.joined(separator: ", ")) { _ in option.command }
                    }
                }
                if !panel.status.isEmpty { element("panel-status", panel.status, role: panel.action ? .button : .staticText) { _ in panel.statusCommand } }
                for (i, theme) in PageTheme.allCases.enumerated() {
                    element("panel-theme-\(i)", "\(theme.label) Page", value: panel.theme == i ? "Selected" : nil) { _ in .theme(theme) }
                }
                element("panel-credits", "Credits") { _ in .credits }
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
    /// The paper of the window and of the Auto page, as on the iPhone.
    static let paper = NSColor(name: "paper") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.067, green: 0.067, blue: 0.067, alpha: 1) : NSColor(srgbRed: 0.91, green: 0.91, blue: 0.898, alpha: 1)
    }

    /// The word being read. Dark enough on white (5.2:1) and light enough on black (10:1). As on the iPhone.
    static let spoken = NSColor(name: "spoken") { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 1, green: 0.62, blue: 0.04, alpha: 1) : NSColor(srgbRed: 0.76, green: 0.25, blue: 0.05, alpha: 1)
    }
}
