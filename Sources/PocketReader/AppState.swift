import AppKit
import Carbon.HIToolbox
import Combine
import ServiceManagement

/// Ties the shortcut, the text grab, the engine, the voices and the speaker together.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    let engine = SpeechEngine()
    let voices = VoiceStore()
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
        engine.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        voices.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        voices.onError = { [weak self] message in self?.lastMessage = message }
        speaker.onError = { [weak self] message in self?.lastMessage = message }
        speaker.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
    }

    func start() {
        Log.info("app: launch, trusted=\(TextGrabber.isTrusted)")
        hotKey = HotKey(keyCode: kVK_Escape, modifiers: optionKey) { [weak self] in self?.hotKeyPressed() }
        if hotKey == nil { lastMessage = "Could not register \(Self.shortcutLabel)" }
        if !TextGrabber.isTrusted { TextGrabber.requestTrust() }
        engine.start()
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
        guard engine.status == .ready else {
            lastMessage = "Engine not ready: \(engine.status.label)"
            Log.info("speak: refused, engine \(engine.status.label)")
            NSSound.beep()
            return
        }
        lastMessage = ""
        var id = voice
        var file = voices.fileURL(for: id)
        if file == nil {
            // Not downloaded (yet): read with the bundled voice.
            lastMessage = "\(voices.name(of: id)) is not downloaded; reading with \(voices.name(of: Settings.defaultVoice))"
            id = Settings.defaultVoice
            file = voices.fileURL(for: id)
        }
        guard let file else {
            lastMessage = "Voice file missing: \(voices.name(of: id))"
            Log.info("speak: refused, no file for voice \(id)")
            NSSound.beep()
            return
        }
        speaker.speak(text, voice: id, voiceFile: file, tts: engine)
    }

    /// Selects a voice and starts its download when it is not on this Mac yet.
    func selectVoice(_ id: String) {
        voice = id
        if voices.fileURL(for: id) == nil { voices.download(id) }
    }

    /// Deletes a downloaded voice; the selection falls back to the bundled one.
    func deleteVoice(_ id: String) {
        if speaker.isActive, speaker.voice == id { speaker.stop() }
        voices.delete(id)
        if voice == id { voice = Settings.defaultVoice }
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

    /// At exit the speaker stops; the engine is not torn down, the process end frees it.
    func shutdown() {
        speaker.stop()
    }
}
