// The direct build only: the App Store updates its own build, and its target
// never links Sparkle (UpdaterTests scans for both).
#if !APPSTORE
import AppKit
import Sparkle

/// Sparkle 2, updating the direct build from Luna's own site (`SUFeedURL`,
/// `AppLinks.updatesFeed`). Never in the test host or a Debug build
/// (`UpdaterMode`), and not until the owner has set the public key.
///
/// Sparkle's own daily schedule is the only periodic work, after it has asked
/// the user once (second launch). Luna is an accessory app, so scheduled
/// updates use Sparkle's gentle reminders, and the update window puts Luna in
/// the Dock (`DockPresence`) while it is up.
@MainActor @Observable
final class Updater: NSObject {
    static let shared = Updater()

    /// What project.yml ships until the owner pastes the real `SUPublicEDKey`.
    nonisolated static let pendingPublicKey = "SET-BEFORE-FIRST-RELEASE"

    private(set) var controller: SPUStandardUpdaterController?
    /// Mirrors `SPUUpdater.canCheckForUpdates`: false during a check, or with no updater.
    private(set) var canCheck = false
    /// Mirrors `automaticallyChecksForUpdates`, which Sparkle also sets when the user answers its prompt.
    private var automatic = false

    var checksAutomatically: Bool {
        get { automatic }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    #if DEBUG
    nonisolated private static let isDebugBuild = true
    #else
    nonisolated private static let isDebugBuild = false
    #endif

    var mode: UpdaterMode { .decide(testHost: HookServer.isTestHost, debug: Self.isDebugBuild) }

    /// KVO, not polling: Sparkle changes both on the main thread when they change.
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    @ObservationIgnored private let dock: DockPresence

    private init(dock: DockPresence = .shared) {
        self.dock = dock
        super.init()
    }

    /// From `applicationDidFinishLaunching`. A no-op unless the mode is on and the key is set.
    func start() {
        guard mode == .on, controller == nil,
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              key != Self.pendingPublicKey else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        observations = [
            controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
                MainActor.assumeIsolated { self?.canCheck = updater.canCheckForUpdates }
            },
            controller.updater.observe(\.automaticallyChecksForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
                MainActor.assumeIsolated { self?.automatic = updater.automaticallyChecksForUpdates }
            },
        ]
    }

    /// "Check for Updates…": Settings and both menus.
    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }
}

extension Updater: SPUUpdaterDelegate {
    /// A beta build takes the beta channel's items too; a stable only items with no channel.
    nonisolated func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        AppVersion.current.channel.allowedChannels
    }
}

extension Updater: SPUStandardUserDriverDelegate {
    // Sparkle's documented gentle reminders for an app with no Dock icon
    // (sparkle-project.org/documentation/gentle-reminders): its alert would
    // otherwise appear behind other apps with nothing to bring it forward.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool,
                                                               forUpdate update: SUAppcastItem,
                                                               state: SPUUserUpdateState) {
        MainActor.assumeIsolated { dock.opened(self) }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { dock.closed(self) }
    }
}
#endif
