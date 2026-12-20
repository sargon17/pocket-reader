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
    let aligner = WordAligner()
    /// Show the words one at a time while reading.
    @Published private(set) var wordReader = Settings.wordReader
    @Published var voice: String = Settings.voice { didSet { Settings.voice = voice } }
    @Published private(set) var trusted = TextGrabber.isTrusted
    @Published private(set) var lastMessage = ""
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled

    static let shortcutLabel = "⌥Esc"
    private var hotKey: HotKey?
    private var wordPanel: WordPanelController?
    private var bag = Set<AnyCancellable>()

    private init() {
        // Re-publish child changes so the menu redraws.
        engine.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        voices.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        voices.onError = { [weak self] message in self?.lastMessage = message }
        speaker.onError = { [weak self] message in self?.lastMessage = message }
        speaker.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        aligner.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
    }

    func start() {
        Log.info("app: launch, trusted=\(TextGrabber.isTrusted)")
        hotKey = HotKey(keyCode: kVK_Escape, modifiers: optionKey) { [weak self] in self?.hotKeyPressed() }
        if hotKey == nil { lastMessage = "Could not register \(Self.shortcutLabel)" }
        if !TextGrabber.isTrusted { TextGrabber.requestTrust() }
        engine.start()
        wordPanel = WordPanelController(state: self)
        if wordReader { setWordReader(true) }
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
        Books.shared.pause() // one voice at a time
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

    /// Turns the word panel on or off. Turning it on downloads the word timing model when it is missing;
    /// until that is ready, the word times are estimated.
    func setWordReader(_ on: Bool) {
        wordReader = on
        Settings.wordReader = on
        Log.info("words: word reader \(on ? "on" : "off")")
        if on {
            let aligner = aligner
            speaker.align = { tokens, samples in
                await aligner.align(tokens, samples: samples, sampleRate: WordClock.sampleRate)
            }
            aligner.start()
        } else {
            speaker.align = nil
            aligner.stop()
        }
    }

    /// Deletes the word timing model. The word reader needs it, so it turns off too.
    func deleteWordModel() {
        setWordReader(false)
        aligner.deleteModel()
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
    /// The aligner must be (see `AlignerCore.close`).
    func shutdown() {
        speaker.stop()
        aligner.shutdown()
    }
}
