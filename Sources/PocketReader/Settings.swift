import Foundation

/// User choices kept in UserDefaults.
enum Settings {
    static let defaultVoice = "michael"
    static let defaultVoiceBaseURL = "https://github.com/sargon17/pocket-reader/releases/download/voices-english_2026-10/"
    static let minSpeed: Float = 1.0
    static let maxSpeed: Float = 2.0

    private static let d = UserDefaults.standard

    static var speed: Float {
        get { let v = d.float(forKey: "speed"); return v == 0 ? 1.0 : min(max(v, minSpeed), maxSpeed) }
        set { d.set(newValue, forKey: "speed") }
    }
    static var voice: String {
        get { d.string(forKey: "voice") ?? defaultVoice }
        set { d.set(newValue, forKey: "voice") }
    }
    /// The yes to the use rules of the Blue voices.
    static var blueAgreed: Bool {
        get { d.bool(forKey: "blueAgreed") }
        set { d.set(newValue, forKey: "blueAgreed") }
    }
    /// Show the words one at a time while reading.
    static var wordReader: Bool {
        get { d.bool(forKey: "wordReader") }
        set { d.set(newValue, forKey: "wordReader") }
    }
    /// Where voices download from. Override: `defaults write dev.pocketreader.PocketReader voiceBaseURL -string <url>`.
    static var voiceBaseURL: URL {
        d.string(forKey: "voiceBaseURL").flatMap(URL.init(string:)) ?? URL(string: defaultVoiceBaseURL)!
    }
    /// "-debugSupport /path", only in a debug build (SyncDebug.swift). Such a test copy also asks for no permission.
    static var testFolder: String? {
        #if DEBUG
        d.string(forKey: "debugSupport")
        #else
        nil
        #endif
    }
    static var supportDirectory: URL {
        if let testFolder { return URL(fileURLWithPath: testFolder, isDirectory: true) }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PocketReader", isDirectory: true)
    }
    static var voicesDirectory: URL { supportDirectory.appendingPathComponent("voices", isDirectory: true) }
}
