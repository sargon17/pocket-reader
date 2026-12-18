import AppKit
import Carbon.HIToolbox
import Combine
import ServiceManagement

/// Ties the shortcut, the text grab, the server and the speaker together.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    let server = ServerManager()
    let speaker = Speaker()
    @Published var voice: String = Settings.voice { didSet { Settings.voice = voice } }
    @Published private(set) var trusted = TextGrabber.isTrusted
    @Published private(set) var lastMessage = ""
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled

    static let shortcutLabel = "⌥Esc"
    private var hotKey: HotKey?
    private var bag = Set<AnyCancellable>()

    private init() {
        // Re-publish child changes so the menu redraws.
        server.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        speaker.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
    }

    func start() {
        Log.info("app: launch, trusted=\(TextGrabber.isTrusted)")
        hotKey = HotKey(keyCode: kVK_Escape, modifiers: optionKey) { [weak self] in self?.hotKeyPressed() }
        if hotKey == nil { lastMessage = "Could not register \(Self.shortcutLabel)" }
        if !TextGrabber.isTrusted { TextGrabber.requestTrust() }
        server.start()
        // Pick up the Accessibility grant without a relaunch.
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let t = TextGrabber.isTrusted
                if t != self.trusted { self.trusted = t; Log.info("app: trusted=\(t)") }
            }
        }
    }

    /// Shortcut: stop if reading, otherwise read the selection.
    func hotKeyPressed() {
        Log.info("hotkey: pressed (state=\(speaker.state))")
        if speaker.isActive { speaker.stop(); return }
        readSelection()
    }

    func readSelection() {
        Task {
            guard let (text, source) = await TextGrabber.selectedText() else {
                lastMessage = TextGrabber.isTrusted ? "No selected text found" : "Grant Accessibility permission"
                Log.info("grab: nothing (trusted=\(TextGrabber.isTrusted))")
                NSSound.beep()
                return
            }
            Log.info("grab: \(text.count) chars via \(source.rawValue): \"\(text.prefix(60))\"")
            read(text)
        }
    }

    func read(_ text: String) {
        guard server.status == .ready else {
            lastMessage = "Server not ready: \(server.status.label)"
            Log.info("speak: refused, server \(server.status.label)")
            NSSound.beep()
            return
        }
        lastMessage = ""
        speaker.speak(text, voice: voice, server: server.baseURL)
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            lastMessage = "Launch at login: \(error.localizedDescription)"
            Log.info("app: launch at login error \(error)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
        Log.info("app: launch at login = \(launchAtLogin)")
    }

    func shutdown() {
        speaker.stop()
        server.stop()
    }
}
