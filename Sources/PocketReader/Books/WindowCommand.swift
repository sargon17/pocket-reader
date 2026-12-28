import AppKit
import PocketReaderUI
import ReaderCore

/// Something the user asked the window to do: from a window event (`PR_EVENT_*`), a key, or a menu item.
/// Plain values, so the mapping is tested without a window (WindowCommandTests).
enum WindowCommand: Equatable {
    case jump(Int)
    case select(UUID?)
    case paste
    case openFile
    case togglePlay
    case back
    case forward
    case toggleVoice
    /// 0...1; `commit` on release, otherwise the labels follow the thumb.
    case scrub(Double, commit: Bool)
    case stopFollowing
    case backToWord
    /// A native menu (`PR_MENU_*`) at a point in the view, with the row's id for PR_MENU_ROW.
    case menu(UInt32, CGPoint, String?)
    case toggleContents
    case chapter(Int)
    case dismiss
    case dismissNotice
    case previousChapter
    case nextChapter
    /// One step bigger (+1) or smaller (-1) on ReadingSettings.sizes.
    case textStep(Int)
    case look(Look)
    /// Delete… on a text (the Delete key on the selection, or a row's menu): asks first.
    case confirmDelete(UUID)
    case setRate(Float)
    case setPace(Double)
    case setTextSize(Double)
    /// A voice id, or `WindowCommand.macVoice`.
    case pickVoice(String)
    case credits
    /// Show or hide the sidebar (the toolbar button, ⌃⌘S, View > Show Sidebar).
    case toggleSidebar
    /// Play on the home view's Continue card: open the text and play it.
    case playItem(UUID)
    /// A note's mark, at a point in the view, and a picture: their numbers in the page's structure.
    case note(Int, CGPoint)
    case figure(Int)
    /// A picture that still has to be cut out of its PDF is near the screen; a picture's file can't be read.
    case figureShown(Int)
    case figureFailed(Int)
    case retryImages
    case section(HomeSection)
    case filter(ArticleFilter)
    case retryArticle(UUID)
    case removeArticle(UUID)
    /// A day of the heatmap, a period, a step back or forward in time, a bar.
    case statsDay(Int)
    case statsPeriod(Period)
    case statsStep(Int)
    case statsBar(Int)
    /// The sync button: its sheet.
    case sync
    case theme(PageTheme)
    case font(PageFont)
    case spacing(PageSpacing)
    case margins(PageMargins)

    static let macVoice = "system"

    /// A window event. Nil for an event this build does not know.
    static func event(_ kind: UInt32, _ a: Int64, _ b: Int64, _ text: String?) -> WindowCommand? {
        switch kind {
        case PR_EVENT_WORD_CLICKED: return .jump(Int(a))
        // A row always sends its id: without one the event is broken, not "select nothing".
        case PR_EVENT_SELECT: return text.flatMap(UUID.init(uuidString:)).map { .select($0) }
        case PR_EVENT_PASTE: return .paste
        case PR_EVENT_OPEN_FILE: return .openFile
        case PR_EVENT_TOGGLE_PLAY: return .togglePlay
        case PR_EVENT_BACK: return .back
        case PR_EVENT_FORWARD: return .forward
        case PR_EVENT_VOICE: return .toggleVoice
        case PR_EVENT_SCRUB: return .scrub(min(max(Double(a) / 1_000_000, 0), 1), commit: b != 0)
        case PR_EVENT_SCROLLED: return .stopFollowing
        case PR_EVENT_BACK_TO_WORD: return .backToWord
        case PR_EVENT_MENU:
            return .menu(UInt32(truncatingIfNeeded: a), point(b), text)
        case PR_EVENT_CONTENTS: return .toggleContents
        case PR_EVENT_CHAPTER: return .chapter(Int(a))
        case PR_EVENT_DISMISS: return .dismiss
        case PR_EVENT_DISMISS_NOTICE: return .dismissNotice
        case PR_EVENT_TOGGLE_SIDEBAR: return .toggleSidebar
        // The Library row: no text selected, so the home view shows.
        case PR_EVENT_HOME: return .select(nil)
        case PR_EVENT_PLAY_ITEM: return text.flatMap(UUID.init(uuidString:)).map { .playItem($0) }
        case PR_EVENT_NOTE: return .note(Int(a), point(b))
        case PR_EVENT_FIGURE: return .figure(Int(a))
        case PR_EVENT_FIGURE_SHOWN: return .figureShown(Int(a))
        case PR_EVENT_FIGURE_FAILED: return .figureFailed(Int(a))
        case PR_EVENT_RETRY_IMAGES: return .retryImages
        case PR_EVENT_SECTION: return pick(HomeSection.allCases, a).map { .section($0) }
        case PR_EVENT_FILTER: return pick(ArticleFilter.allCases, a).map { .filter($0) }
        case PR_EVENT_ARTICLE_RETRY: return text.flatMap(UUID.init(uuidString:)).map { .retryArticle($0) }
        case PR_EVENT_ARTICLE_REMOVE: return text.flatMap(UUID.init(uuidString:)).map { .removeArticle($0) }
        case PR_EVENT_STATS_DAY: return .statsDay(Int(a))
        case PR_EVENT_STATS_PERIOD: return pick(Period.allCases, a).map { .statsPeriod($0) }
        case PR_EVENT_STATS_STEP: return .statsStep(a < 0 ? -1 : 1)
        case PR_EVENT_STATS_BAR: return .statsBar(Int(a))
        case PR_EVENT_SYNC: return .sync
        default: return nil
        }
    }

    /// `b` packs a point: (x << 32) | (y & 0xffffffff), PR_POINT_X/Y.
    private static func point(_ b: Int64) -> CGPoint {
        CGPoint(x: CGFloat(Int32(truncatingIfNeeded: b >> 32)), y: CGFloat(Int32(truncatingIfNeeded: b)))
    }

    private static func pick<T>(_ all: [T], _ index: Int64) -> T? { index >= 0 && index < all.count ? all[Int(index)] : nil }

    /// The window's keys, as ReaderView.shortcuts and LibraryView had them. Nil: the key goes to Blood.
    /// `overlayOpen`: the contents panel or the credits show, so Esc closes them. `selection`: what Delete deletes.
    static func key(code: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags, overlayOpen: Bool, selection: UUID? = nil) -> WindowCommand? {
        let flags = modifiers.intersection([.command, .option, .control, .shift])
        if flags == [.command, .control] { return characters?.lowercased() == "s" ? .toggleSidebar : nil }
        if flags.contains(.command) {
            guard flags.subtracting(.shift) == .command, let key = characters else { return nil }
            switch key {
            case "v": return .paste
            case "o": return .openFile
            case "t": return .toggleContents
            case "[": return .previousChapter
            case "]": return .nextChapter
            case "+", "=": return .textStep(1)
            case "-": return .textStep(-1)
            case "1": return .look(.page)
            case "2": return .look(.word)
            case "3": return .look(.cover)
            default: return nil
            }
        }
        guard flags.isEmpty else { return nil }
        switch code {
        case 53: return overlayOpen ? .dismiss : nil // Esc
        case 49: return .togglePlay // Space
        case 123: return .back // ←
        case 124: return .forward // →
        case 51, 117: return selection.map { .confirmDelete($0) } // Delete, forward delete
        default: return characters?.lowercased() == "m" ? .toggleVoice : nil
        }
    }
}

/// One item of a native menu, as plain data: what it says, whether it has the check mark, what it does.
struct MenuEntry: Equatable {
    var title: String
    var checked = false
    var symbol: String?
    /// ⌘ and this key, shown in the menu.
    var key: String?
    var command: WindowCommand?
    var submenu: [MenuEntry]?

    static let separator = MenuEntry(title: "-")
    var isSeparator: Bool { title == "-" && command == nil && submenu == nil }

    /// The AppKit menu; picking an item hands its command to `perform`.
    @MainActor static func menu(_ entries: [MenuEntry], perform: @escaping (WindowCommand) -> Void) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for entry in entries {
            if entry.isSeparator { menu.addItem(.separator()); continue }
            let item: NSMenuItem
            if let command = entry.command {
                item = MenuAction(entry.title) { perform(command) }
            } else {
                item = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
            }
            item.state = entry.checked ? .on : .off
            if let symbol = entry.symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            if let key = entry.key {
                item.keyEquivalent = key
                item.keyEquivalentModifierMask = .command
            }
            if let submenu = entry.submenu { item.submenu = Self.menu(submenu, perform: perform) }
            menu.addItem(item)
        }
        return menu
    }
}

/// A menu item that runs a closure.
final class MenuAction: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { run() }
}
