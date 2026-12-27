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
    let blue = BluePack()
    /// Asks for a yes to the rules of the Blue voices.
    var agreeToBlue: (String) -> Bool = BlueTerms.ask
    let speaker = Speaker()
    @Published private(set) var timingError: String?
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
        engine.blue = blue.core
        blue.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &bag)
        blue.onReady = { [weak self] in
            guard let self, Blue.isBlue(voice) else { return }
            blue.core.warmUp()
            Books.shared.reader?.voiceArrived()
        }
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
        if Blue.isBlue(voice) {
            // A download that was interrupted goes on.
            if blue.status == .ready { blue.core.warmUp() } else if Settings.blueAgreed { blue.download() }
        }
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
        var file = voiceFile(id)
        if file == nil {
            // Not downloaded (yet): read with the bundled voice.
            lastMessage = "\(voiceName(id)) is not downloaded; reading with \(voices.name(of: Settings.defaultVoice))"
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

    /// The file that a voice reads with, or nil when it is not on this Mac.
    func voiceFile(_ id: String) -> URL? { Blue.isBlue(id) ? blue.fileURL(for: id) : voices.fileURL(for: id) }
    func voiceName(_ id: String) -> String { Blue.isBlue(id) ? Blue.name(id) : voices.name(of: id) }

    /// Selects a voice and starts its download when it is not on this Mac yet. The first Blue voice asks for a yes to
    /// its rules; after a no everything stays as it was, and `selected` is not called.
    func selectVoice(_ id: String, selected: @escaping () -> Void = {}) {
        if Blue.isBlue(id), blue.status != .ready, !Settings.blueAgreed {
            // Later: a menu is still closing.
            DispatchQueue.main.async { [self] in
                guard agreeToBlue(id) else { return }
                Settings.blueAgreed = true
                selectVoice(id, selected: selected)
            }
            return
        }
        voice = id
        if !Blue.isBlue(id) {
            if voices.fileURL(for: id) == nil { voices.download(id) }
        } else if blue.status == .ready { blue.core.warmUp() } else { blue.download() }
        selected()
    }

    /// Deletes the Blue voices; the selection falls back to the bundled one.
    func deleteBlue() {
        if speaker.isActive, Blue.isBlue(speaker.voice) { speaker.stop() }
        blue.delete()
        guard Blue.isBlue(voice) else { return }
        voice = Settings.defaultVoice
        Books.shared.reader?.voiceArrived()
    }

    /// Deletes a downloaded voice; the selection falls back to the bundled one.
    func deleteVoice(_ id: String) {
        if speaker.isActive, speaker.voice == id { speaker.stop() }
        voices.delete(id)
        if voice == id { voice = Settings.defaultVoice }
    }

    func setWordReader(_ on: Bool) {
        wordReader = on
        Settings.wordReader = on
        timingError = nil
        speaker.align = nil
        guard on else { return }
        // The closure owns the model only while Word Reader is enabled.
        let recognizer = TinyASR()
        speaker.align = { [weak self] tokens, samples in
            do {
                return try await recognizer.align(tokens, samples: samples)
            } catch {
                Log.info("words: TinyASR failed: \(error.localizedDescription)")
                if self?.wordReader == true { self?.timingError = error.localizedDescription }
                return nil
            }
        }
        Log.info("words: using bundled TinyASR (English)")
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
        speaker.align = nil
    }
}
