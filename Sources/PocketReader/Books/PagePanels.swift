import AppKit
import Quartz
import ReaderCore

/// The text of a note, in a popover at its mark, in the page's colours and typeface.
@MainActor
enum NotePopover {
    static func show(_ note: Note, at point: CGPoint, in view: NSView, settings: ReadingSettings) {
        let width: CGFloat = 340, inset = NSSize(width: 14, height: 14)
        let spacing = NSMutableParagraphStyle()
        spacing.paragraphSpacing = 8
        spacing.lineSpacing = 2
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 0))
        text.textStorage?.setAttributedString(NSAttributedString(string: note.text, attributes: [
            .font: settings.font.font(size: 15), .foregroundColor: settings.theme.text, .paragraphStyle: spacing,
        ]))
        text.isEditable = false
        text.drawsBackground = false
        text.textContainerInset = inset
        text.isVerticallyResizable = true
        text.setAccessibilityLabel("Note")
        let scroll = NSScrollView()
        scroll.drawsBackground = settings.theme == .paper
        scroll.backgroundColor = settings.theme.background
        scroll.hasVerticalScroller = true
        scroll.documentView = text
        text.layoutManager?.ensureLayout(for: text.textContainer!)
        let height = (text.layoutManager?.usedRect(for: text.textContainer!).height ?? 60) + 2 * inset.height
        let controller = NSViewController()
        controller.view = scroll
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.contentSize = NSSize(width: width, height: min(height, 360))
        popover.behavior = .transient
        popover.appearance = settings.theme.appearance
        popover.show(relativeTo: NSRect(x: point.x - 4, y: point.y - 6, width: 8, height: 12), of: view, preferredEdge: .maxY)
    }
}

/// A picture of the page, large: the Mac's own Quick Look, which zooms and closes with Esc or Space.
@MainActor
final class PictureViewer: NSObject, @preconcurrency QLPreviewPanelDataSource {
    static let shared = PictureViewer()

    private final class Item: NSObject, QLPreviewItem {
        let previewItemURL: URL?
        let previewItemTitle: String?
        init(url: URL, title: String?) { (previewItemURL, previewItemTitle) = (url, title) }
    }
    private var item: Item?

    func show(_ url: URL, title: String?) {
        guard FileManager.default.fileExists(atPath: url.path), let panel = QLPreviewPanel.shared() else { return }
        item = Item(url: url, title: title)
        panel.dataSource = self
        panel.reloadData()
        panel.makeKeyAndOrderFront(nil)
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { item == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! { item }
}
