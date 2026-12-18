import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Settings installs the luna mod by driving the `claude` CLI. What it runs
/// and how it reads the answers are pinned here; running them is not.
struct ClaudePluginInstallerTests {

    // MARK: - Version

    @Test func theVersionIsReadFromClaudeVersion() {
        #expect(ClaudePluginInstaller.parseVersion("2.1.285 (Claude Code)\n") == "2.1.285")
        #expect(ClaudePluginInstaller.parseVersion("2.1.290-dev (Claude Code)") == "2.1.290")
        #expect(ClaudePluginInstaller.parseVersion("command not found") == nil)
    }

    @Test func versionsCompareNumerically() {
        #expect(ClaudePluginInstaller.version("2.1.287", isAtLeast: "2.1.287"))
        #expect(ClaudePluginInstaller.version("2.1.300", isAtLeast: "2.1.287"))
        #expect(ClaudePluginInstaller.version("2.2.0", isAtLeast: "2.1.287"))
        #expect(!ClaudePluginInstaller.version("2.1.285", isAtLeast: "2.1.287"))
        #expect(!ClaudePluginInstaller.version("2.1.29", isAtLeast: "2.1.287"), "287 is not 2.87")
    }

    // MARK: - What is installed

    private let pluginList = Data("""
    [
      {"id": "orc@orc", "version": "0.22.0", "enabled": true},
      {"id": "luna@luna", "version": "0.2.0", "enabled": false}
    ]
    """.utf8)

    @Test func theInstalledModIsFoundInThePluginList() {
        let found = ClaudePluginInstaller.installedLuna(fromPluginList: pluginList)
        #expect(found == .init(version: "0.2.0", isEnabled: false))
    }

    @Test func noModMeansNil() {
        #expect(ClaudePluginInstaller.installedLuna(fromPluginList: Data("[]".utf8)) == nil)
        #expect(ClaudePluginInstaller.installedLuna(fromPluginList: Data("not json".utf8)) == nil)
    }

    private let ours = "/Users/a/Library/Application Support/Luna/ClaudePlugin"

    @Test func theMarketplaceIsOursOnlyWhenItPointsAtOurCopy() {
        let local = Data("""
        [{"name": "luna", "source": "directory", "path": "\(ours)"}]
        """.utf8)
        let github = Data("""
        [{"name": "luna", "source": "github", "repo": "HigorAlves/luna"}]
        """.utf8)
        #expect(ClaudePluginInstaller.marketplace(fromList: local, ourDirectory: ours) == .ours)
        #expect(ClaudePluginInstaller.marketplace(fromList: github, ourDirectory: ours) == .elsewhere)
        #expect(ClaudePluginInstaller.marketplace(fromList: Data("[]".utf8), ourDirectory: ours) == .absent)
    }

    // MARK: - The commands

    @Test func aFirstInstallAddsTheMarketplaceThenThePlugin() {
        #expect(ClaudePluginInstaller.installCommands(marketplace: .absent, installed: nil, ourDirectory: ours) == [
            ["plugin", "marketplace", "add", ours],
            ["plugin", "install", "luna@luna"],
        ])
    }

    /// Our copy was refreshed from the app; Claude Code re-reads it, then
    /// updates the plugin it cached.
    @Test func reinstallingOverAnOlderCopyUpdates() {
        #expect(ClaudePluginInstaller.installCommands(marketplace: .ours,
                                                      installed: .init(version: "0.1.0", isEnabled: true),
                                                      ourDirectory: ours) == [
            ["plugin", "marketplace", "update", "luna"],
            ["plugin", "update", "luna@luna"],
        ])
    }

    /// Someone who added the GitHub marketplace by hand keeps it.
    @Test func aMarketplaceAddedElsewhereIsLeftAlone() {
        #expect(ClaudePluginInstaller.installCommands(marketplace: .elsewhere, installed: nil, ourDirectory: ours) == [
            ["plugin", "install", "luna@luna"],
        ])
    }

    @Test func aDisabledModIsEnabledRatherThanReinstalled() {
        let commands = ClaudePluginInstaller.installCommands(marketplace: .ours,
                                                             installed: .init(version: "0.2.0", isEnabled: false),
                                                             ourDirectory: ours)
        #expect(commands.last == ["plugin", "enable", "luna@luna"])
    }

    @Test func uninstallingRemovesOnlyWhatLunaAdded() {
        #expect(ClaudePluginInstaller.uninstallCommands(marketplace: .ours) == [
            ["plugin", "uninstall", "luna@luna"],
            ["plugin", "marketplace", "remove", "luna"],
        ])
        #expect(ClaudePluginInstaller.uninstallCommands(marketplace: .elsewhere) == [
            ["plugin", "uninstall", "luna@luna"],
        ])
    }

    // MARK: - The bundled copy

    @Test func theBundledVersionIsReadFromItsManifest() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let manifest = dir.appendingPathComponent("plugin/luna/.claude-plugin")
        try FileManager.default.createDirectory(at: manifest, withIntermediateDirectories: true)
        try Data(#"{"name":"luna","version":"0.3.1"}"#.utf8)
            .write(to: manifest.appendingPathComponent("plugin.json"))
        #expect(ClaudePluginInstaller.pluginVersion(inMarketplace: dir) == "0.3.1")
        try? FileManager.default.removeItem(at: dir)
    }
}

/// Runs the real `claude` CLI. Opt-in, and only against a throwaway
/// configuration: `TEST_RUNNER_LUNA_CLI_INTEGRATION=1
/// TEST_RUNNER_CLAUDE_CONFIG_DIR=/tmp/somewhere xcodebuild test …`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_CLI_INTEGRATION"] != nil
                              && ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] != nil), .tags(.process))
struct ClaudePluginManagerIntegrationTests {
    @Test func installsAndUninstallsTheBundledMod() async {
        let manager = ClaudePluginManager.shared
        await manager.refresh()
        #expect(manager.bundledVersion != nil, "the app bundle carries the plugin")
        guard case .ready = manager.status else {
            Issue.record("claude not found: \(manager.status)")
            return
        }

        await manager.install()
        #expect(manager.installed?.version == manager.bundledVersion, "\(manager.log)")

        await manager.uninstall()
        #expect(manager.installed == nil, "\(manager.log)")
    }
}
