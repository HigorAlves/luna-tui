import Foundation
import Security

/// Luna's items in the login Keychain: one generic password per key, under
/// the service `dev.higoralves.Luna`. Changing it orphans every saved key.
public enum Keychain {
    public static let service = "dev.higoralves.Luna"

    /// What every query about `key` starts from.
    private static func item(_ key: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: key]
    }

    /// Replaces whatever was kept for `key`. The new item belongs to this Mac
    /// alone and opens only while it is unlocked: never synced to iCloud,
    /// never carried to another Mac.
    public static func write(_ value: String, for key: String) {
        SecItemDelete(item(key) as CFDictionary)
        var fresh = item(key)
        fresh[kSecValueData] = Data(value.utf8)
        fresh[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        fresh[kSecAttrSynchronizable] = kCFBooleanFalse
        SecItemAdd(fresh as CFDictionary, nil)
    }

    public static func read(_ key: String) -> String? {
        var query = item(key)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func remove(_ key: String) {
        SecItemDelete(item(key) as CFDictionary)
    }
}

/// The app's Keychain items, read once at launch and then served from memory:
/// a Keychain read can block, and pollers and views ask for keys all the time.
/// Safe from any thread.
public final class KeychainStore: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    /// Items whose Keychain value is known (read at launch, read once since,
    /// or written): an item named at run time (a GitHub account's token) is
    /// read the first time it's asked for, then served from memory too.
    private var known: Set<String> = []
    /// Writes reach the login Keychain: never in the test host, never for a memory store.
    private let persists: Bool

    /// The store that reaches the login Keychain, reading `keys` once now.
    /// The app decides `persists` (the test host starts empty and stays in
    /// memory: it runs as Luna.app, so these would be the user's own secrets)
    /// and which `keys` are Luna's own.
    public init(persists: Bool, keys: [String]) {
        self.persists = persists
        guard persists else { return }
        for key in keys { values[key] = Keychain.read(key); known.insert(key) }
    }

    /// A store held in memory only, never the Keychain: a test's own.
    public init(memory: [String: String]) {
        persists = false
        values = memory
    }

    public func get(_ key: String) -> String? {
        let cached: String?? = lock.withLock { !persists || known.contains(key) ? .some(values[key]) : nil }
        if let cached { return cached }
        let read = Keychain.read(key)
        return lock.withLock {
            if known.insert(key).inserted { values[key] = read }
            return values[key]
        }
    }

    public func set(_ key: String, value: String) {
        lock.withLock { values[key] = value; known.insert(key) }
        if persists { Keychain.write(value, for: key) }
    }

    /// Forgets `key`. The Keychain is asked to delete it only if Luna had
    /// it, or never read it (an item named at run time).
    public func remove(_ key: String) {
        let held = lock.withLock { values.removeValue(forKey: key) != nil || known.insert(key).inserted }
        if held, persists { Keychain.remove(key) }
    }
}
