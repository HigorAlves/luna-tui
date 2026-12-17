import Foundation

/// Which updates a build follows: a beta takes betas and stables, a stable only stables.
enum UpdateChannel: String, Sendable {
    case beta, stable

    /// A version with a pre-release part (`0.2.0-beta.3`) is a beta.
    nonisolated static func of(version: String) -> UpdateChannel { version.contains("-") ? .beta : .stable }

    /// Sparkle's `allowedChannels(for:)`: an item with no channel is on every list,
    /// so a stable build, allowing none, sees stables only.
    nonisolated var allowedChannels: Set<String> { self == .beta ? ["beta"] : [] }

    nonisolated var label: String { self == .beta ? "Beta" : "Stable" }
}

/// The running build, as its Info.plist says: the version comes from the release tag, the build
/// from the commit count (docs/notch/RELEASING.md).
struct AppVersion: Equatable, Sendable {
    let version: String
    let build: String

    nonisolated var channel: UpdateChannel { .of(version: version) }
    nonisolated var label: String { "\(version) (\(build))" }

    /// "–" for a key the dictionary lacks, so a label always reads as one.
    nonisolated static func from(_ info: [String: Any]) -> AppVersion {
        AppVersion(version: info["CFBundleShortVersionString"] as? String ?? "–",
                   build: info["CFBundleVersion"] as? String ?? "–")
    }

    static var current: AppVersion { from(Bundle.main.infoDictionary ?? [:]) }
}

/// Whether the updater runs (`Updater`, direct build only). Here, beside the
/// version, so Settings' wording (`UpdatesStatus`) compiles in both builds.
enum UpdaterMode: Equatable, Sendable {
    case on
    case off(Reason)

    enum Reason: Equatable, Sendable {
        /// Tests run inside Luna.app: no Sparkle defaults, no network.
        case testHost
        /// A Debug build is unsigned and versioned 0.1.1 forever: an update would replace it.
        case debugBuild
    }

    nonisolated static func decide(testHost: Bool, debug: Bool) -> UpdaterMode {
        if testHost { return .off(.testHost) }
        if debug { return .off(.debugBuild) }
        return .on
    }
}
