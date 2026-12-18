import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Gets the text the user has selected in the front app.
/// 1. Accessibility: `kAXSelectedTextAttribute` on the focused element (no side effects).
/// 2. Fallback: post ⌘C, wait for the pasteboard to change, read it, then restore the old pasteboard.
enum TextGrabber {
    enum Source: String { case accessibility = "AX", copy = "⌘C" }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt that sends the user to System Settings > Privacy > Accessibility.
    @discardableResult
    static func requestTrust() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    static func selectedText() async -> (String, Source)? {
        let front = NSWorkspace.shared.frontmostApplication
        Log.info("grab: front app \(front?.bundleIdentifier ?? "?") trusted=\(isTrusted)")
        if let pid = front?.processIdentifier, let text = axSelectedText(pid: pid), !text.isBlank {
            return (text, .accessibility)
        }
        if let text = await copySelection(), !text.isBlank {
            return (text, .copy)
        }
        return nil
    }

    // MARK: Accessibility

    private static func axSelectedText(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        // Chromium/Electron apps (T3 Code, VS Code, Slack…) build their AX tree only on request.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetMessagingTimeout(app, 0.25)

        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused, CFGetTypeID(element) == AXUIElementGetTypeID()
        else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element as! AXUIElement, kAXSelectedTextAttribute as CFString, &value) == .success
        else { return nil }
        return value as? String
    }

    // MARK: ⌘C fallback

    private static func copySelection() async -> String? {
        let pb = NSPasteboard.general
        let saved = snapshot(pb)
        let before = pb.changeCount

        postCommandC()
        // Wait up to 400 ms for the front app to write the copy.
        var copied: String?
        for _ in 0..<40 {
            try? await Task.sleep(nanoseconds: 10_000_000)
            if pb.changeCount != before {
                copied = pb.string(forType: .string)
                break
            }
        }
        if pb.changeCount != before { restore(saved, to: pb) }
        return copied
    }

    private static func postCommandC() {
        let src = CGEventSource(stateID: .combinedSessionState)
        let c = CGKeyCode(kVK_ANSI_C)
        let down = CGEvent(keyboardEventSource: src, virtualKey: c, keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: c, keyDown: false)
        // Set the flags explicitly so a still-held ⌥ from the shortcut does not turn this into ⌥⌘C.
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    private typealias Snapshot = [[NSPasteboard.PasteboardType: Data]]

    private static func snapshot(_ pb: NSPasteboard) -> Snapshot {
        (pb.pasteboardItems ?? []).map { item in
            var d: [NSPasteboard.PasteboardType: Data] = [:]
            for t in item.types { if let data = item.data(forType: t) { d[t] = data } }
            return d
        }
    }

    private static func restore(_ saved: Snapshot, to pb: NSPasteboard) {
        pb.clearContents()
        let items = saved.map { dict -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (t, data) in dict { item.setData(data, forType: t) }
            return item
        }
        if !items.isEmpty { pb.writeObjects(items) }
    }
}

extension String {
    var isBlank: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
