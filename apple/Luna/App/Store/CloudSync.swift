import Foundation
import Security

/// Whether Luna's store syncs through the user's own iCloud, and if not, why.
///
/// Three things must agree: the build carries the iCloud entitlement (unsigned
/// Debug builds and the test host don't), the user left Settings → General →
/// iCloud on, and this is not the test host, which runs as the user.
enum CloudSync {
    enum Mode: Equatable, Sendable {
        case cloud(container: String)
        case local(Reason)
    }

    enum Reason: Equatable, Sendable { case notEntitled, turnedOff, testHost }

    /// The private database every Luna (both Mac builds, the iOS app) shares.
    static let container = "iCloud.dev.higoralves.Luna"

    static func mode(entitled: Bool, enabled: Bool, testHost: Bool) -> Mode {
        if testHost { return .local(.testHost) }
        if !entitled { return .local(.notEntitled) }
        if !enabled { return .local(.turnedOff) }
        return .cloud(container: container)
    }

    /// This process's mode for the switch.
    static func mode(enabled: Bool) -> Mode {
        mode(entitled: entitled, enabled: enabled, testHost: HookServer.isTestHost)
    }

    /// The switch in Settings → General → iCloud: on until the user turns it off.
    static func enabled(in defaults: UserDefaults = .standard) -> Bool {
        Preference.iCloudSync.read(Bool.self, from: defaults) ?? true
    }

    /// Whether this process was signed with CloudKit in its iCloud services.
    /// Asked of the process, not assumed from the build: `CKContainer` traps
    /// without the entitlement, so nothing touches CloudKit unless this is true.
    static let entitled: Bool = {
        guard let task = SecTaskCreateFromSelf(nil),
              let value = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil),
              let services = value as? [String] else { return false }
        return services.contains("CloudKit") || services.contains("CloudKit-Anonymous")
    }()
}
