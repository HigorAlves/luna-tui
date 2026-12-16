import Foundation

/// This device's name in synced records: a UUID made once and kept, so every
/// device writes only rows of its own and two never edit the same one.
struct DeviceIdentity: Sendable {
    /// This Mac's, read once per launch.
    static let current = DeviceIdentity()

    let id: String

    /// Reads the saved id, or makes one and saves it — except into the
    /// standard defaults from the test host, which are the user's own.
    init(defaults: UserDefaults = .standard) {
        let key = Preference.deviceId.rawValue
        if let saved = defaults.string(forKey: key) {
            id = saved
            return
        }
        id = UUID().uuidString
        if defaults !== UserDefaults.standard || !HookServer.isTestHost {
            defaults.set(id, forKey: key)
        }
    }
}
