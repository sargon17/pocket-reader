import Foundation

/// User choices kept in UserDefaults.
enum Settings {
    static let defaultPort = 8765
    static let defaultVoice = "michael"
    static let voices = [
        "michael", "alba", "marius", "javert", "jean", "anna", "vera", "fantine", "charles",
        "paul", "eponine", "azelma", "george", "mary", "jane", "eve", "cosette",
        "bill_boerst", "peter_yearsley", "stuart_bell", "caro_davy",
    ]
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
    static var port: Int {
        let p = d.integer(forKey: "port"); return p == 0 ? defaultPort : p
    }
    static var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/PocketReader", isDirectory: true)
    }
}
