import AppKit
import Observation
import ReaderCore
import SwiftUI
import UniformTypeIdentifiers

/// The library window: what is open, what is being added, and what went wrong.
@Observable @MainActor
final class Books {
    static let shared = Books()

    let library: Library
    /// Tests give it a library in a temporary folder.
    init(library: Library) { self.library = library }
    convenience init() { self.init(library: .shared) }
    var selection: UUID? { didSet { if selection != oldValue { open(selection) } } }
    private(set) var reader: Reader?
    private(set) var isImporting = false

    private func open(_ id: UUID?) {
        reader?.close()
        reader = id.flatMap(library.item).map { Reader(item: $0, library: library) }
    }

    /// Stops the book, when the menu bar starts to read a selection.
    func pause() { reader?.pause() }

    func close() {
        reader?.close()
    }

    func open(_ urls: [URL]) {
        for url in urls { add { try await Importer.read(url) } }
    }

    func paste() {
        let board = NSPasteboard.general
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return open(urls)
        }
        let text = board.string(forType: .string) ?? ""
        add { try Importer.paste(text) }
    }

    func add(_ read: @escaping @Sendable () async throws -> ImportedText) {
        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                let imported = try await Task.detached(operation: read).value
                let item = try library.add(imported)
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
            if !runeContent(in: window) { swiftUIContent(in: window) }
            window.setFrameAutosaveName("Library")
            if !window.setFrameUsingName("Library") { window.center() }
            let min = window.contentMinSize, size = window.contentRect(forFrameRect: window.frame).size
            if size.width < min.width || size.height < min.height {
                window.setContentSize(NSSize(width: max(size.width, min.width), height: max(size.height, min.height)))
            }
            self.window = window
        }
        NSApp.setActivationPolicy(.regular)
        // The Rune spike's self test opens the first text by itself (RunePageView.selfTest).
        if ProcessInfo.processInfo.environment["PR_SELFTEST"] != nil, Books.shared.selection == nil {
            Books.shared.selection = Books.shared.library.items.first?.id
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Rune draws the whole window (WindowView): a transparent title bar over it, the title only for ⌘-Tab,
    /// Mission Control and VoiceOver, the traffic lights in Rune's top left corner. False when Rune is not
    /// there (built without the Rust library, `runePage NO`, or no GPU surface).
    private func runeContent(in window: NSWindow) -> Bool {
        guard RunePage.isOn else { return false }
        let view = WindowView(frame: NSRect(x: 0, y: 0, width: 1040, height: 720))
        window.contentView = view
        guard view.ui != nil else {
            view.stop()
            Log.info("rune: no GPU surface, the window uses SwiftUI")
            return false
        }
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentMinSize = NSSize(width: 720, height: 480)
        window.makeFirstResponder(view)
        return true
    }

    /// The SwiftUI window of #17, while it is still here.
    private func swiftUIContent(in window: NSWindow) {
        let host = NSHostingController(rootView: LibraryView())
        host.sceneBridgingOptions = [.toolbars, .title]
        window.contentViewController = host
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 1040, height: 720))
        window.contentMinSize = NSSize(width: 640, height: 420)
    }

    func windowDidResize(_ notification: Notification) { (window?.contentView as? WindowView)?.titleBarChanged() }
    func windowDidEnterFullScreen(_ notification: Notification) { (window?.contentView as? WindowView)?.titleBarChanged() }
    func windowDidExitFullScreen(_ notification: Notification) { (window?.contentView as? WindowView)?.titleBarChanged() }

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
        Books.shared.close()
        Books.shared.selection = nil
        NSApp.setActivationPolicy(.accessory)
    }
}

struct LibraryView: View {
    @State private var books = Books.shared
    @State private var picksFile = false
    @State private var deleting: LibraryItem?
    @State private var isTargeted = false

    var body: some View {
        NavigationSplitView {
            List(selection: $books.selection) {
                ForEach(books.library.items) { item in
                    Row(item: item, cover: books.library.cover(item.id))
                        .tag(item.id)
                        .contextMenu { Button("Delete…") { deleting = item } }
                }
            }
            .onDeleteCommand { deleting = books.selection.flatMap(books.library.item) }
            .overlay { if books.library.items.isEmpty { Text("No texts").foregroundStyle(.tertiary) } }
            .navigationSplitViewColumnWidth(min: 240, ideal: 290, max: 420)
            .toolbar {
                ToolbarItemGroup {
                    Button("Paste", systemImage: "doc.on.clipboard") { books.paste() }
                        .help("Add the text you copied (⌘V)")
                    Button("Open File…", systemImage: "plus") { picksFile = true }
                        .help("Open a PDF, EPUB, text or Markdown file (⌘O)")
                }
            }
        } detail: {
            if let reader = books.reader {
                ReaderView(reader: reader, library: books.library).id(reader.item.id)
            } else {
                empty
            }
        }
        .overlay { if books.isImporting { ProgressView("Opening…").padding(24).background(.regularMaterial, in: .rect(cornerRadius: 12)) } }
        .overlay { if isTargeted { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 3).padding(4).allowsHitTesting(false) } }
        .onDrop(of: [.fileURL, .plainText], isTargeted: $isTargeted, perform: drop)
        .background {
            Group {
                Button("Paste") { books.paste() }.keyboardShortcut("v")
                Button("Open") { picksFile = true }.keyboardShortcut("o")
            }
            .hidden()
        }
        .fileImporter(isPresented: $picksFile, allowedContentTypes: Importer.types, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { books.open(urls) }
        }
        .confirmationDialog("Delete “\(deleting?.title ?? "")” and your place in it?", isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { item in
            Button("Delete", role: .destructive) { books.delete(item.id) }
        }
        .frame(minWidth: 640, minHeight: 420)
    }

    private var empty: some View {
        ContentUnavailableView {
            Label(books.library.items.isEmpty ? "Nothing to read yet" : "Pick a text", systemImage: "waveform")
        } description: {
            Text("Paste a text, or open a PDF, EPUB, text or Markdown file. You can also drop a file here.")
        } actions: {
            HStack {
                Button("Paste Text") { books.paste() }
                Button("Open File…") { picksFile = true }
            }
            .fixedSize()
        }
    }

    private func drop(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in Books.shared.open([url]) }
                }
            } else if provider.canLoadObject(ofClass: String.self) {
                handled = true
                _ = provider.loadObject(ofClass: String.self) { text, _ in
                    guard let text else { return }
                    Task { @MainActor in Books.shared.add { try Importer.paste(text) } }
                }
            }
        }
        return handled
    }
}

private struct Row: View {
    let item: LibraryItem
    let cover: URL

    var body: some View {
        HStack(spacing: 12) {
            CoverView(item: item, file: cover, side: 52).frame(width: 36, height: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.body.weight(.medium)).foregroundStyle(.primary).lineLimit(2)
                if let author = item.author { Text(author).lineLimit(1) }
                Text(detail).monospacedDigit().foregroundStyle(.tertiary).lineLimit(1)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }

    /// How far, and how long is left. The title is enough for a text not started.
    private var detail: String {
        if item.progress >= 1 { return "Finished" }
        let left = ReadingSettings.shared.seconds(for: item.length - item.position).readingTime
        return item.position == 0 ? left : "\(Int(item.progress * 100))% · \(left) left"
    }
}
