import Foundation
import Observation
import LunaRuntime

// MARK: - ClaudePluginInstaller
// Installs the luna Claude Code mod from the copy bundled in Luna.app (see
// scripts/notch/bundle-claude-plugin.sh), by driving the `claude` CLI exactly as a
// person would. The decisions are pure and tested; `ClaudePluginManager` runs them.
//
// The app copies the bundle to Application Support first: Claude Code keeps a
// directory marketplace by path, and an app bundle moves on every update.

enum ClaudePluginInstaller {

    /// Mods load from this release on.
    static let minimumVersion = "2.1.287"
    static let pluginId = "luna@luna"
    static let marketplaceName = "luna"

    /// Where the marketplace lives once copied out of the app.
    static var marketplaceDirectory: URL {
        HookServer.supportDir.appendingPathComponent("ClaudePlugin")
    }

    /// The copy built into the app.
    static var bundledMarketplace: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("ClaudePlugin")
    }

    struct Installed: Equatable, Sendable {
        var version: String
        var isEnabled: Bool
    }

    enum Marketplace: Equatable, Sendable {
        case absent
        /// Points at Luna's own copy: Luna may update and remove it.
        case ours
        /// Added by hand, for instance from GitHub: left alone.
        case elsewhere
    }

    /// Best effort, for a status dot: Claude Code's own record of installed
    /// plugins. Not readable from the sandbox; Settings asks the CLI properly.
    static var isInstalled: Bool {
        let file = HookServer.claudeDirectory.appendingPathComponent("plugins/installed_plugins.json")
        return (try? Data(contentsOf: file)).map(isInstalled(inRecord:)) ?? false
    }

    static func isInstalled(inRecord data: Data) -> Bool {
        let record = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return (record?["plugins"] as? [String: Any])?[pluginId] != nil
    }

    // MARK: Reading answers

    /// `2.1.285 (Claude Code)` → `2.1.285`.
    static func parseVersion(_ output: String) -> String? {
        guard let match = output.firstMatch(of: /(\d+)\.(\d+)\.(\d+)/) else { return nil }
        return "\(match.1).\(match.2).\(match.3)"
    }

    static func version(_ version: String, isAtLeast minimum: String) -> Bool {
        let a = version.split(separator: ".").map { Int($0) ?? 0 }
        let b = minimum.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return true
    }

    /// The mod's entry in `claude plugin list --json`.
    static func installedLuna(fromPluginList data: Data) -> Installed? {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
              let entry = list.first(where: { $0["id"] as? String == pluginId })
        else { return nil }
        return Installed(version: entry["version"] as? String ?? "?",
                         isEnabled: entry["enabled"] as? Bool ?? true)
    }

    /// Whose `luna` marketplace, from `claude plugin marketplace list --json`.
    static func marketplace(fromList data: Data, ourDirectory: String) -> Marketplace {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
              let entry = list.first(where: { $0["name"] as? String == marketplaceName })
        else { return .absent }
        let path = entry["path"] as? String
        return entry["source"] as? String == "directory" && path.map(standardized) == standardized(ourDirectory)
            ? .ours : .elsewhere
    }

    private static func standardized(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    static func pluginVersion(inMarketplace directory: URL) -> String? {
        let manifest = directory.appendingPathComponent("plugin/luna/.claude-plugin/plugin.json")
        guard let data = try? Data(contentsOf: manifest),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        return json["version"] as? String
    }

    // MARK: Deciding what to run

    static func installCommands(marketplace: Marketplace, installed: Installed?, ourDirectory: String) -> [[String]] {
        var commands: [[String]] = []
        switch marketplace {
        case .absent:    commands.append(["plugin", "marketplace", "add", ourDirectory])
        case .ours:      commands.append(["plugin", "marketplace", "update", marketplaceName])
        case .elsewhere: break
        }
        if let installed {
            commands.append(["plugin", "update", pluginId])
            if !installed.isEnabled { commands.append(["plugin", "enable", pluginId]) }
        } else {
            commands.append(["plugin", "install", pluginId])
        }
        return commands
    }

    static func uninstallCommands(marketplace: Marketplace) -> [[String]] {
        var commands = [["plugin", "uninstall", pluginId]]
        if marketplace == .ours { commands.append(["plugin", "marketplace", "remove", marketplaceName]) }
        return commands
    }
}

// MARK: - ClaudePluginManager

/// The state behind Settings' Mod pane: is `claude` here, is it new enough,
/// is the mod installed and current — and the install, update and uninstall
/// buttons. Direct build only: a sandboxed app cannot start another program.
@MainActor
@Observable
final class ClaudePluginManager {
    static let shared = ClaudePluginManager()

    enum Status: Equatable {
        case unknown
        /// No `claude` on the login shell's PATH or in the usual places.
        case noCLI
        case ready(cliVersion: String, installed: ClaudePluginInstaller.Installed?)
    }

    private(set) var status: Status = .unknown
    private(set) var isWorking = false
    /// What the last action printed, for the pane's disclosure.
    private(set) var log = ""
    /// The version inside this build of Luna.
    let bundledVersion = ClaudePluginInstaller.bundledMarketplace.flatMap(ClaudePluginInstaller.pluginVersion)

    private var cli: URL?
    private var shellPath: String?

    var cliIsRecentEnough: Bool {
        guard case .ready(let version, _) = status else { return false }
        return ClaudePluginInstaller.version(version, isAtLeast: ClaudePluginInstaller.minimumVersion)
    }

    var installed: ClaudePluginInstaller.Installed? {
        if case .ready(_, let installed) = status { return installed }
        return nil
    }

    var updateAvailable: Bool {
        guard let installed, let bundledVersion else { return false }
        return installed.version != bundledVersion
    }

    #if !APPSTORE
    func refresh() async {
        if cli == nil { await locateCLI() }
        guard cli != nil, let output = await run(["--version"]),
              let version = ClaudePluginInstaller.parseVersion(output.stdout)
        else {
            status = .noCLI
            return
        }
        let list = await run(["plugin", "list", "--json"])
        let installed = list.flatMap { ClaudePluginInstaller.installedLuna(fromPluginList: Data($0.stdout.utf8)) }
        status = .ready(cliVersion: version, installed: installed)
    }

    func install() async {
        await perform { manager in
            try manager.copyBundledMarketplace()
            let ours = ClaudePluginInstaller.marketplaceDirectory.path
            let marketplace = await manager.currentMarketplace()
            return ClaudePluginInstaller.installCommands(marketplace: marketplace,
                                                         installed: manager.installed, ourDirectory: ours)
        }
    }

    func uninstall() async {
        await perform { manager in
            ClaudePluginInstaller.uninstallCommands(marketplace: await manager.currentMarketplace())
        }
    }

    private func perform(_ plan: (ClaudePluginManager) async throws -> [[String]]) async {
        guard !isWorking else { return }
        isWorking = true
        log = ""
        defer { isWorking = false }
        do {
            for command in try await plan(self) {
                log += "$ claude " + command.joined(separator: " ") + "\n"
                guard let result = await run(command) else {
                    log += "Could not run claude.\n"
                    break
                }
                log += result.stdout + result.stderr
                if result.exitCode != 0 { break }
            }
        } catch {
            log += error.localizedDescription + "\n"
        }
        await refresh()
    }

    private func currentMarketplace() async -> ClaudePluginInstaller.Marketplace {
        guard let list = await run(["plugin", "marketplace", "list", "--json"]) else { return .absent }
        return ClaudePluginInstaller.marketplace(fromList: Data(list.stdout.utf8),
                                                 ourDirectory: ClaudePluginInstaller.marketplaceDirectory.path)
    }

    /// Replaces Luna's copy of the marketplace with this build's.
    private func copyBundledMarketplace() throws {
        guard let source = ClaudePluginInstaller.bundledMarketplace,
              FileManager.default.fileExists(atPath: source.path)
        else { throw CocoaError(.fileNoSuchFile) }
        let destination = ClaudePluginInstaller.marketplaceDirectory
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: destination)
    }

    // MARK: Running claude

    /// `claude` is wherever the user's login shell finds it — Homebrew, npm,
    /// the native installer — and a GUI app does not inherit that PATH.
    private func locateCLI() async {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let found = await LoginShell.locate("claude", fallbacks: [
            home + "/.local/bin/claude", home + "/.claude/local/claude",
            "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
        ])
        cli = found.url
        shellPath = found.path
    }

    private func run(_ arguments: [String]) async -> LoginShell.Output? {
        guard let cli else { return nil }
        return await LoginShell.run(cli, arguments, path: shellPath, timeout: 120)
    }
    #endif
}
