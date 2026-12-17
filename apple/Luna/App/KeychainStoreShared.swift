import LunaCore

extension KeychainStore {
    /// The app's store: in memory in the test host, else the login Keychain with Luna's own items read at launch.
    static let shared = KeychainStore(persists: !HookServer.isTestHost, keys: Integration.allKeychainKeys)
}
