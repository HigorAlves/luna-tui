import AppKit

/// Raises the terminal a session runs in. Error and Finished both use it, so
/// "Open terminal" means the session's own window, whichever view says it.
enum TerminalOpener {
    /// Terminals tried, in order, when the session's own is not running.
    static let known = ["com.mitchellh.ghostty", "com.googlecode.iterm2", "com.apple.Terminal", "net.kovidgoyal.kitty",
                        "com.github.wez.wezterm", "org.alacritty", "com.microsoft.VSCode"]

    /// The app to raise: the session's own if it runs, else the one chosen in
    /// Settings → Sessions if it runs, else the first known terminal that
    /// does; nil when none runs.
    static func target(own: String?, running: [String], preferred: String? = nil) -> String? {
        if let own, running.contains(own) { return own }
        if let preferred, running.contains(preferred) { return preferred }
        return known.first { running.contains($0) }
    }

    enum Destination: Equatable { case agentsWindow, app(String), none }

    /// Where "Open terminal" goes. A session Luna started has no terminal:
    /// its bundle id is Luna's own, and its window is the Agents window.
    static func destination(own: String?, lunaBundleId: String?, running: [String], preferred: String? = nil) -> Destination {
        if let own, own == lunaBundleId { return .agentsWindow }
        return target(own: own, running: running, preferred: preferred).map(Destination.app) ?? .none
    }

    /// Whether the session's own terminal is running.
    @MainActor
    static func ownIsRunning(_ task: AgentTask?) -> Bool {
        guard let own = task?.terminalBundleId else { return false }
        return NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == own }
    }

    @MainActor
    static func open(for task: AgentTask?) {
        open(own: task?.terminalBundleId, in: .live)
    }

    /// Opens the session's terminal, then — with an editor chosen in
    /// Settings and running — hands it to the tiler to put beside the
    /// editor. Setting off or editor not running: opened, and nothing else.
    @MainActor
    static func open(own: String?, in world: World) {
        let running = world.running()
        let destination = destination(own: own, lunaBundleId: world.lunaBundleId, running: running, preferred: world.preferred())
        switch destination {
        case .agentsWindow: world.openAgents()
        case .app(let id):  world.raise(id)
        case .none:         world.openTerminal()
        }
        #if !APPSTORE
        if let editor = world.editor(), let tiler = world.tiler,
           SessionTiling.shouldTile(setting: editor, editorRunning: running.contains(editor), destination: destination) {
            tiler.tile(editor: editor, beside: destination)
        }
        #endif
    }

    /// What Open terminal reads and does: live, or a test's fakes.
    @MainActor
    struct World {
        /// The running apps' bundle IDs.
        var running: @MainActor () -> [String]
        var lunaBundleId: String?
        /// Brings a running app forward.
        var raise: @MainActor (String) -> Void
        var openAgents: @MainActor () -> Void
        /// Opens Terminal.app, the terminal every Mac has.
        var openTerminal: @MainActor () -> Void
        /// The editor a session's terminal goes beside, by bundle ID; nil for off.
        var editor: @MainActor () -> String?
        #if !APPSTORE
        var tiler: (any SessionTiler)?
        #endif
        /// The terminal chosen in Settings → Sessions, by bundle ID; nil for automatic.
        var preferred: @MainActor () -> String? = { nil }

        static var live: World {
            let world = World(
                running: { NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier) },
                lunaBundleId: Bundle.main.bundleIdentifier,
                raise: { id in NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == id }?.activate() },
                openAgents: { AppDelegate.shared?.openAgents() },
                // None is running: the one chosen in Settings if it is installed, else the one every Mac has.
                openTerminal: {
                    let chosen = SessionsSettings.preferredTerminal().flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
                    NSWorkspace.shared.open(chosen ?? URL(filePath: "/System/Applications/Utilities/Terminal.app"))
                },
                editor: { SnapService.shared.tilingEditor },
                preferred: { SessionsSettings.preferredTerminal() })
            #if APPSTORE
            return world
            #else
            var tiling = world
            tiling.tiler = TerminalOpener.tiler
            return tiling
            #endif
        }
    }

    #if !APPSTORE
    /// Puts the terminal beside the editor once it is open; set at launch in
    /// the direct build, nil in the test host, which tiles no window of the
    /// user's.
    @MainActor static var tiler: (any SessionTiler)?
    #endif
}
