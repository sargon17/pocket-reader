import CryptoKit
import Foundation
import IOKit
import Security

/// The session and this Mac's id, in the login keychain. (The keychain of the iPhone, whose items can stay on one
/// device, is closed to an app without a provisioning profile.)
struct SyncKeychain: Sendable {
    enum Key: String { case token, device }

    var service = "\(Bundle.main.bundleIdentifier ?? "dev.pocketreader.PocketReader").sync"
    /// Migration Assistant copies the login keychain to a new Mac. So the id carries the Mac it was made on, and on
    /// another one it does not count: two Macs with one id would overwrite each other's stats.
    var machine = Self.thisMachine

    private func query(_ key: Key) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key.rawValue]
    }

    /// Nil when there is none. Throws when the Keychain cannot say: that is not the same as none.
    func read(_ key: Key) throws -> String? {
        var query = query(key)
        query[kSecReturnData as String] = true
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = found as? Data else { throw error(status) }
        return String(decoding: data, as: UTF8.self)
    }

    func write(_ value: String, _ key: Key) throws {
        delete(key)
        var item = query(key)
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrLabel as String] = "Pocket Reader Sync"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw error(status) }
    }

    func delete(_ key: Key) { SecItemDelete(query(key) as CFDictionary) }

    /// The id of this device, made at the first need.
    func deviceID() throws -> String {
        if let saved = try read(.device)?.split(separator: " "), saved.count == 2, saved[1] == machine { return String(saved[0]) }
        let id = UUID().uuidString
        try write("\(id) \(machine)", .device)
        return id
    }

    /// A hash, so that the Mac's own number is written nowhere.
    private static let thisMachine: String = {
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { IOObjectRelease(entry) }
        let number = IORegistryEntryCreateCFProperty(entry, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
        return SHA256.hash(data: Data((number ?? "").utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }()

    private func error(_ status: OSStatus) -> NSError {
        Log.info("sync: Keychain \(status)")
        return NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
}
