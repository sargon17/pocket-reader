#if DEBUG
import Foundation

/// For tests, never in a Release build: "-debugSyncServer http://127.0.0.2:8787" gives a server,
/// "-debugSyncName anna" signs in to it through `POST /auth/dev`, "-debugSyncCostly YES" takes the network for a
/// hotspot, and "-debugSupport /path" keeps the library, and everything else the app saves, in another folder.
extension Sync {
    nonisolated static var debugServerAddress: URL? { UserDefaults.standard.string(forKey: "debugSyncServer").flatMap(URL.init(string:)) }

    nonisolated static var debugCostly: Bool { UserDefaults.standard.bool(forKey: "debugSyncCostly") }

    func debugSignIn() async {
        guard !signedIn, blocked == nil, let name = UserDefaults.standard.string(forKey: "debugSyncName") else { return }
        do { try signedIn(try await client.signIn("auth/dev", ["name": name])) } catch { Log.info("test sign-in failed: \(error)") }
    }
}
#endif
