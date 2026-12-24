import AppKit

/// Before the first Blue download: what it is, what it costs, and the rules that come with it. The licence of the
/// voices (OpenRAIL-M) binds the person who uses them, so nothing of the pack downloads before the yes.
@MainActor
enum BlueTerms {
    /// The licence, with its use rules first: they are at the end of the file.
    static let rules: String = {
        let text = Bundle.main.url(forResource: "LICENSE.OpenRAIL-M", withExtension: nil, subdirectory: "Licenses/Blue")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            ?? "The rules are in third_party/Blue/Licenses/LICENSE.OpenRAIL-M, next to the app's source."
        guard let rules = text.range(of: "Attachment A\n", options: .backwards) else { return text }
        return text[rules.lowerBound...] + "\n\n" + text
    }()

    static func ask(for id: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Get \(Blue.name(id))"
        alert.informativeText = """
            \(Blue.name(id)) is an AI voice that reads on your Mac, also without a connection. All \(Blue.voices.count) \
            Blue voices come in one download, \(Blue.size).

            By agreeing you accept the use rules: nothing unlawful or harmful, no posing as a real person, and say it is \
            AI when you share its speech.
            """
        alert.addButton(withTitle: "Agree and Download")
        alert.addButton(withTitle: "Cancel")
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 380, height: 130)
        scroll.borderType = .bezelBorder
        if let view = scroll.documentView as? NSTextView {
            view.string = rules
            view.isEditable = false
            view.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            view.textContainerInset = NSSize(width: 6, height: 6)
            view.setAccessibilityLabel("The full use rules")
        }
        alert.accessoryView = scroll
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}
