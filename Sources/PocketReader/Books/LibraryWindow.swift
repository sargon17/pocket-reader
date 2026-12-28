import AppKit
import Observation
import ReaderCore
import UniformTypeIdentifiers

/// The library window: what is open, what is being added, and what went wrong.
@Observable @MainActor
final class Books {
    static let shared = Books()

    let library: Library
    /// Tests give it a library in a temporary folder.
    init(library: Library, sync: Sync? = nil) {
        self.library = library
        self.sync = sync
    }
    /// Nil without a sync server. It looks at the library before anything is read.
    @ObservationIgnored let sync: Sync?
    convenience init() {
        self.init(library: .shared, sync: Sync(library: .shared))
    }
    /// Whether sync was ever on: only then does the app load the library before its window opens.
    static var hasSynced: Bool {
        FileManager.default.fileExists(atPath: Settings.supportDirectory.appendingPathComponent("Library/sync.json").path)
    }
    var selection: UUID? { didSet { if selection != oldValue { open(selection) } } }
    private(set) var reader: Reader?
    /// Goes up each time `reader` is replaced, so a view can tell a new book from the old one (an object's
    /// identity can come back after it is freed).
    private(set) var generation = 0
    private(set) var isImporting = false

    /// Links that wait to become articles, oldest first, and why the ones that failed did.
    private(set) var pending: [ArticleInbox.Entry] = []
    private(set) var articleErrors: [UUID: String] = [:]
    private(set) var isFetching = false
    /// Goes up when a link is added, so the window can show it waiting among the articles.
    private(set) var linksAdded = 0
    /// The link pasted last: its article opens when it is in.
    private var openArticle: UUID?
    /// Where links wait, and what turns one into an article. Tests give their own.
    @ObservationIgnored var inbox: () throws -> ArticleInbox = { try ArticleInbox() }
    @ObservationIgnored var fetch: (URL) async throws -> ImportedText = { try await ArticleImporter.read($0) }

    private func open(_ id: UUID?) {
        reader?.close()
        reader = id.flatMap(library.item).map { Reader(item: $0, library: library) }
        generation += 1
    }

    /// Stops the book, when the menu bar starts to read a selection.
    func pause() { reader?.pause() }

    func close() {
        reader?.close()
    }

    /// Files, web links, and `pocketreader://article?url=…` from the Share menu.
    func open(_ urls: [URL]) {
        for url in urls {
            if url.isFileURL { add { try await Importer.read(url) }; continue }
            let shared = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "url" }?.value
            guard let link = ArticleInbox.articleURL(url.scheme == Self.scheme ? shared ?? "" : url.absoluteString) else {
                LibraryWindow.shared.refuse(InboxError.invalidURL.localizedDescription)
                continue
            }
            queue(link)
        }
    }
    static let scheme = "pocketreader"

    func paste() {
        let board = NSPasteboard.general
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return open(urls)
        }
        addText(board.string(forType: .string) ?? (board.readObjects(forClasses: [NSURL.self]) as? [URL])?.first?.absoluteString ?? "")
    }

    /// A text by itself is a text; one HTTPS link is an article.
    func addText(_ text: String) {
        if let url = ArticleInbox.articleURL(text) { queue(url) } else { add { try Importer.paste(text) } }
    }

    // MARK: Articles

    func queue(_ url: URL) {
        do {
            let entry = try inbox().enqueue(url)
            openArticle = entry.id
            if !pending.contains(where: { $0.id == entry.id }) { pending.append(entry) }
            // The library's page shows the link while it becomes an article, and then the article opens.
            selection = nil
            linksAdded += 1
            fetchArticles(retrying: openArticle)
        } catch { LibraryWindow.shared.refuse(error.localizedDescription) }
    }

    func removeArticle(_ id: UUID) {
        guard let entry = pending.first(where: { $0.id == id }) else { return }
        do {
            try inbox().remove(entry)
            pending.removeAll { $0.id == id }
            articleErrors[id] = nil
            if openArticle == id { openArticle = nil }
        } catch { LibraryWindow.shared.refuse(error.localizedDescription) }
    }

    /// Turns the waiting links into articles, one after another. A link that failed waits until it is tried again.
    @discardableResult
    func fetchArticles(retrying id: UUID? = nil) -> Task<Void, Never>? {
        guard !isFetching else { return nil }
        isFetching = true
        return Task {
            defer { isFetching = false }
            do {
                let inbox = try inbox()
                var attempted = id.map { Set(articleErrors.keys).subtracting([$0]) } ?? []
                while true {
                    pending = try inbox.entries()
                    guard let entry = pending.first(where: { !attempted.contains($0.id) }) else { break }
                    attempted.insert(entry.id)
                    articleErrors[entry.id] = nil
                    do {
                        let item: LibraryItem
                        if let saved = library.article(entry.url) { item = saved } else {
                            item = try await library.add(try await fetch(entry.url), requestedURL: entry.url)
                        }
                        for saved in pending where saved.url == entry.url {
                            do {
                                try inbox.remove(saved)
                                articleErrors[saved.id] = nil
                                if openArticle == saved.id { openArticle = nil; selection = item.id }
                            } catch {
                                attempted.insert(saved.id)
                                articleErrors[saved.id] = error.localizedDescription
                            }
                        }
                    } catch {
                        Log.info("library: article import failed: \(error)")
                        articleErrors[entry.id] = error.localizedDescription
                    }
                }
            } catch {
                Log.info("library: article inbox unavailable: \(error)")
                if openArticle != nil { LibraryWindow.shared.refuse(error.localizedDescription) }
            }
        }
    }

    func add(_ read: @escaping @Sendable () async throws -> ImportedText) {
        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                let imported = try await Task.detached(operation: read).value
                let item = try await library.add(imported)
                selection = nil // the same text again gets a new reader, with its new cover and chapters
                selection = item.id
            } catch {
                Log.info("library: import failed: \(error)")
                LibraryWindow.shared.refuse(error.localizedDescription)
            }
        }
    }

    func delete(_ id: UUID) {
        if selection == id { selection = nil }
        if let item = library.item(id) { sync?.deleting(item) }
        library.delete(id)
    }
}

/// The window is AppKit, so the menu bar, the Dock, the shortcut and Open With can all show it.
/// While it is open the app is in the Dock and the ⌘-Tab list, as Mac users expect of a window.
@MainActor
final class LibraryWindow: NSObject, NSWindowDelegate {
    static let shared = LibraryWindow()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 720),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "Pocket Reader"
            window.isReleasedWhenClosed = false
            window.delegate = self
            guard drawnContent(in: window) else { return cannotDraw() }
            window.setFrameAutosaveName("Library")
            if !window.setFrameUsingName("Library") { window.center() }
            self.window = window
        }
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        Books.shared.fetchArticles()
        Books.shared.sync?.foreground()
    }

    /// Blood draws the whole window (WindowView): a transparent title bar over it, the title only for ⌘-Tab,
    /// Mission Control and VoiceOver, the traffic lights in Blood's top left corner. False when Blood could not
    /// make a GPU surface (or the app was built without the Blood library).
    private func drawnContent(in window: NSWindow) -> Bool {
        let view = WindowView(frame: NSRect(x: 0, y: 0, width: 1040, height: 720))
        window.contentView = view
        guard view.ui != nil else {
            view.shutdown()
            window.contentView = nil
            return false
        }
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // An empty unified toolbar: the title bar is as tall as Blood's header, so the traffic lights sit on
        // the header's middle with the header's buttons.
        let toolbar = NSToolbar(identifier: "Library")
        toolbar.showsBaselineSeparator = false
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.contentMinSize = NSSize(width: 720, height: 480)
        window.makeFirstResponder(view)
        return true
    }

    /// No GPU surface for Blood: say so instead of an empty window.
    private func cannotDraw() {
        Log.info("ui: pr_ui_create returned NULL, the library window can't open")
        let alert = NSAlert()
        alert.messageText = "Pocket Reader can’t draw this window on this Mac."
        alert.runModal()
    }

    // The title bar can change without a resize: the next frame checks it (WindowView.willFrame).
    func windowDidEnterFullScreen(_ notification: Notification) { (window?.contentView as? WindowView)?.setNeedsFrame() }
    func windowDidExitFullScreen(_ notification: Notification) { (window?.contentView as? WindowView)?.setNeedsFrame() }

    /// Why a file did not open, as a sheet on the window. Several wait their turn.
    func refuse(_ reason: String) {
        refusals.append(reason)
        if refusals.count == 1 { showRefusal() }
    }
    private var refusals: [String] = []

    private func showRefusal() {
        guard let reason = refusals.first else { return }
        let alert = NSAlert()
        alert.messageText = "Can’t open this"
        alert.informativeText = reason
        guard let window else { alert.runModal(); return refusalEnded() }
        alert.beginSheetModal(for: window) { _ in MainActor.assumeIsolated { self.refusalEnded() } }
    }

    private func refusalEnded() {
        refusals.removeFirst()
        showRefusal()
    }

    func windowWillClose(_ notification: Notification) {
        // Blood goes with the window; the next show() makes a new one.
        (window?.contentView as? WindowView)?.shutdown()
        window = nil
        Books.shared.close()
        Books.shared.selection = nil
        NSApp.setActivationPolicy(.accessory)
    }
}
