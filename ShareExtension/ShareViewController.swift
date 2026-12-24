import AppKit
import UniformTypeIdentifiers

/// "Pocket Reader" in the Mac's Share menu: hands the link to the app, which reads the article and opens it.
/// It has no window of its own. The app checks the link and says when it can't be read.
@objc(ShareViewController)
final class ShareViewController: NSViewController {
    private var started = false

    override func loadView() { view = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1)) }

    override func viewWillAppear() {
        super.viewWillAppear()
        guard !started else { return }
        started = true
        Task { @MainActor in
            var app = URLComponents()
            app.scheme = "pocketreader"
            app.host = "article"
            app.queryItems = [URLQueryItem(name: "url", value: await sharedLink() ?? "")]
            if let url = app.url { NSWorkspace.shared.open(url) }
            extensionContext?.completeRequest(returningItems: nil)
        }
    }

    /// A link, or a text that may be one.
    private func sharedLink() async -> String? {
        let items = extensionContext?.inputItems.compactMap { $0 as? NSExtensionItem } ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        for type in [UTType.url, .plainText] {
            for provider in providers where provider.hasItemConformingToTypeIdentifier(type.identifier) {
                guard let item = try? await provider.loadItem(forTypeIdentifier: type.identifier, options: nil) else { continue }
                if let url = item as? URL { return url.absoluteString }
                if let data = item as? Data { return URL(dataRepresentation: data, relativeTo: nil)?.absoluteString }
                if let text = item as? String { return text }
            }
        }
        return items.lazy.compactMap { $0.attributedContentText?.string }.first
    }
}
