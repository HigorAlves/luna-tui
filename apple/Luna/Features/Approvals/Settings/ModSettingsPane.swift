import SwiftUI
import LunaDesign
import AppKit

/// Settings → Claude Code → Mod: installs the luna Claude Code mod and shows
/// whether it is working. The direct build drives the `claude` CLI itself; the
/// sandboxed App Store build cannot start another program, so it hands the
/// user the two commands instead.
struct ModSettingsPane: View {
    var state: IslandState
    var flash: (String) -> Void

    #if !APPSTORE
    @Environment(ClaudePluginManager.self) private var manager
    @Environment(FeatureFlags.self) private var flags
    @State private var showLog = false
    #endif
    /// Read when the pane shows and after a removal, never as the view is
    /// made: the sidebar remakes this pane on every session change.
    @State private var legacyEvents: [String] = []
    /// The change to settings.json the user is looking at, before saying yes.
    @State private var removal: HookServer.LegacyHookRemoval?

    private var connected: Int { state.claudeSessions.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("The mod runs inside Claude Code and connects every session to the notch: approve and answer it, type into it, stop or compact it, send it a dropped file, and see its context, cost and plan limits. Claude also gets a notify tool to tap you on the shoulder, and /luna starts a focus session.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            #if APPSTORE
            appStoreInstructions
            #else
            statusCard
            actions
            if !manager.log.isEmpty {
                DisclosureGroup("Details", isExpanded: $showLog) {
                    ScrollView {
                        Text(manager.log)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 120)
                }
                .font(.system(size: 12))
            }
            #endif

            if !legacyEvents.isEmpty { legacyHooksCard }

            #if !APPSTORE
            if flags.isOn(.sessionsPro) { CodexHooksCard(flash: flash) }
            #endif

            SettingsFootnote(text: "The mod talks only to Luna on this Mac — no network, no telemetry. If Luna is not running, Claude Code behaves exactly as without it. Sessions already open pick it up after /reload-plugins.")
        }
        .task { legacyEvents = LegacyHooks.events }
        #if !APPSTORE
        .task { await manager.refresh() }
        #endif
    }

    // MARK: - Direct build

    #if !APPSTORE
    private var statusCard: some View {
        SettingsCard {
            SettingsRow(title: "Claude Code", symbol: "terminal",
                        subtitle: cliSubtitle) {
                switch manager.status {
                case .unknown:
                    ProgressView().controlSize(.small)
                case .noCLI:
                    Text("Not found").foregroundStyle(.secondary)
                case .ready(let version, _):
                    Label(version, systemImage: manager.cliIsRecentEnough
                          ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(manager.cliIsRecentEnough ? .green : .orange)
                }
            }
            SettingsRow(title: "Luna mod", symbol: "puzzlepiece.extension", subtitle: modSubtitle) {
                Text(modState)
                    .foregroundStyle(manager.installed?.isEnabled == true ? .primary : .secondary)
            }
            SettingsRow(title: "Connected sessions", symbol: "link") {
                Text(connected == 0 ? "None" : "\(connected)")
                    .monospacedDigit()
                    .foregroundStyle(connected > 0 ? .green : .secondary)
            }
        }
    }

    private var cliSubtitle: String? {
        switch manager.status {
        case .noCLI:
            return "Install Claude Code, then come back to this pane."
        case .ready where !manager.cliIsRecentEnough:
            return "Mods need \(ClaudePluginInstaller.minimumVersion) or later — run claude update. The mod installs now and loads once Claude Code is updated."
        default:
            return nil
        }
    }

    private var modState: String {
        guard let installed = manager.installed else { return "Not installed" }
        if !installed.isEnabled { return "Disabled" }
        return "Installed · \(installed.version)"
    }

    private var modSubtitle: String? {
        if manager.updateAvailable, let bundled = manager.bundledVersion {
            return "This version of Luna ships \(bundled)."
        }
        if manager.installed?.isEnabled == false { return "Turned off in /plugin." }
        return nil
    }

    private var actions: some View {
        HStack(spacing: 8) {
            if manager.isWorking {
                ProgressView().controlSize(.small)
                Text("Working…").foregroundStyle(.secondary)
            }
            Spacer()
            if manager.installed != nil {
                Button("Uninstall") {
                    Task {
                        await manager.uninstall()
                        flash(manager.installed == nil ? "Mod uninstalled." : "Could not uninstall — see Details.")
                    }
                }
                .disabled(manager.isWorking)
            }
            if manager.installed == nil || manager.updateAvailable || manager.installed?.isEnabled == false {
                SettingsAccentButton(installTitle) {
                    Task {
                        await manager.install()
                        flash(manager.installed != nil && !manager.updateAvailable
                              ? "Mod installed. Run /reload-plugins in open sessions."
                              : "Could not install — see Details.")
                    }
                }
                .disabled(manager.isWorking || manager.status == .noCLI || manager.status == .unknown)
            }
        }
    }

    private var installTitle: String {
        guard let installed = manager.installed else { return "Install Mod" }
        return installed.isEnabled ? "Update Mod" : "Turn On"
    }

    #endif

    // MARK: - The old hooks

    /// Luna used to wire luna-hook into settings.json. Luna now answers it at
    /// once with no decision, but each event still starts it for nothing.
    private var legacyHooksCard: some View {
        SettingsCard {
            SettingsRow(title: "Old Luna hooks are still installed", symbol: "exclamationmark.triangle",
                        subtitle: "luna-hook is wired into \(legacyEvents.count) Claude Code event\(legacyEvents.count == 1 ? "" : "s"). The mod replaces it; remove it so Claude Code stops starting it.") {
                Button("Remove…", action: review)
            }
        }
        .sheet(item: Binding(get: { removal.map(ShownRemoval.init) }, set: { if $0 == nil { removal = nil } })) { shown in
            LegacyHooksDiffSheet(removal: shown.removal, cancel: { removal = nil }, remove: { remove(shown.removal) })
        }
    }

    /// Works out the change and shows it; nothing is written yet.
    private func review() {
        do {
            removal = try LegacyHooks.removal()
            if removal == nil { legacyEvents = LegacyHooks.events }
        } catch {
            flash("❌ \(error.localizedDescription)")
        }
    }

    private func remove(_ shown: HookServer.LegacyHookRemoval) {
        do {
            try LegacyHooks.remove(shown: shown)
            flash("Old hooks removed. settings.json was backed up first.")
        } catch {
            flash("❌ \(error.localizedDescription)")
        }
        removal = nil
        legacyEvents = LegacyHooks.events
    }

    // MARK: - App Store build

    #if APPSTORE
    private var appStoreInstructions: some View {
        let marketplace = ClaudePluginInstaller.bundledMarketplace?.path ?? "/Applications/Luna.app/Contents/Resources/ClaudePlugin"
        let commands = "claude plugin marketplace add \"\(marketplace)\"\nclaude plugin install luna@luna"
        return VStack(alignment: .leading, spacing: 12) {
            SettingsCard {
                SettingsRow(title: "Install from Terminal", symbol: "terminal",
                            subtitle: "Luna's App Store version cannot run Claude Code itself. Paste these two commands into a terminal.") {
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(commands, forType: .string)
                        flash("Commands copied.")
                    }
                }
                Text(commands)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                SettingsRow(title: "Connected sessions", symbol: "link") {
                    Text(connected == 0 ? "None" : "\(connected)")
                        .monospacedDigit()
                        .foregroundStyle(connected > 0 ? .green : .secondary)
                }
            }
            SettingsFootnote(text: "Requires Claude Code \(ClaudePluginInstaller.minimumVersion) or later. If you move Luna, run the first command again.")
        }
    }
    #endif
}

/// Luna's old settings hooks, if any are left. The App Store build reaches
/// ~/.claude only through the folder the user granted when installing them.
enum LegacyHooks {
    static var events: [String] {
        withClaudeDirectory(HookServer.legacyHookEvents(claudeDirectory:)) ?? []
    }

    /// What removing would change, for the user to see first.
    static func removal() throws -> HookServer.LegacyHookRemoval? {
        try withClaudeDirectory(HookServer.legacyHookRemoval(claudeDirectory:)) ?? nil
    }

    /// Removes them, only if settings.json is still what `shown` showed.
    static func remove(shown: HookServer.LegacyHookRemoval) throws {
        try withClaudeDirectory { try HookServer.removeLegacyHooks(claudeDirectory: $0, shown: shown) }
    }

    private static func withClaudeDirectory<T>(_ body: (URL) throws -> T) rethrows -> T? {
        #if APPSTORE
        // The sandboxed build reaches ~/.claude only through the bookmark the
        // user granted when they picked the folder.
        guard let bookmark = UserDefaults.standard.data(forKey: "claudeDirectoryBookmark") else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: .withSecurityScope,
                                 relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        return try body(url)
        #else
        return try body(HookServer.claudeDirectory)
        #endif
    }
}

/// The removal as a sheet's item.
private struct ShownRemoval: Identifiable {
    let removal: HookServer.LegacyHookRemoval
    var id: Int { removal.original.hashValue }
}

/// The change to ~/.claude/settings.json, line by line, before the user says
/// yes: only Luna's entries go, and the file is backed up first.
private struct LegacyHooksDiffSheet: View {
    let removal: HookServer.LegacyHookRemoval
    let cancel: () -> Void
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Remove luna-hook from ~/.claude/settings.json?").font(.system(size: 15, weight: .semibold))
            Text("These lines change, from \(removal.events.joined(separator: ", ")). Nothing else in the file moves, and it is backed up first as settings.json.bak-….")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(removal.changes.enumerated()), id: \.offset) { _, line in
                        Text((line.mark == .removed ? "− " : "+ ") + line.text)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(line.mark == .removed ? Color.red : Color.green)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
                .padding(10)
            }
            .frame(height: 220)
            .background(SettingsTheme.tile, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(SettingsTheme.cardStroke))
            .accessibilityLabel("The lines that change")
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Remove", role: .destructive, action: remove)
            }
        }
        .padding(18)
        .frame(width: 560)
    }
}

#if !APPSTORE
/// Codex in a terminal (Labs: Session tools): Luna's handlers in Codex's
/// hooks.json, installed and removed only from the click on the lines shown.
private struct CodexHooksCard: View {
    var flash: (String) -> Void
    @State private var installed = false
    @State private var hasOwn = false
    @State private var found = false
    @State private var edit: ConfigEdit?
    @State private var removing = false

    var body: some View {
        SettingsCard {
            SettingsRow(title: "Codex in a terminal", symbol: "terminal",
                        subtitle: installed
                            ? "Codex's sessions show in the notch, and its permission requests wait there for your click, through Codex's own hooks. Luna gone, Codex carries on."
                            : found ? "Show Codex's terminal sessions in the notch and answer their permission requests there, through Codex's own hooks."
                                    : "Codex hasn't run on this Mac yet.") {
                if hasOwn {
                    Button("Remove…") { review(remove: true) }
                }
                if !installed, found {
                    Button(hasOwn ? "Update…" : "Install…") { review(remove: false) }
                }
            }
            if installed {
                Text("Codex asks you to trust these hooks the next time it starts (Hooks need review → Trust all and continue). Until you do, they don't run; Luna never trusts them for you.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14).padding(.bottom, 10)
            }
        }
        .task { refresh() }
        .sheet(item: $edit) { shown in
            ConfigEditSheet(title: removing ? "Remove Luna's hooks from Codex?" : "Add Luna's hooks to Codex?",
                            note: removing
                                ? "Only Luna's handlers go; your own hooks stay. The file is backed up first as hooks.json.bak-…."
                                : "One handler on six events runs Luna's bridge; your own hooks stay. The file is backed up first as hooks.json.bak-…, and nothing is written if it changes meanwhile.",
                            edit: shown, action: removing ? "Remove" : "Install", destructive: removing,
                            cancel: { edit = nil }, confirm: { apply(shown) })
        }
    }

    private func refresh() {
        guard let i = CodexHookInstaller.live else { return }
        found = i.codexFound
        installed = i.installed
        hasOwn = i.hasOwn
    }

    private func review(remove: Bool) {
        guard let i = CodexHookInstaller.live else { return }
        removing = remove
        do { edit = remove ? i.removalEdit() : try i.installEdit() } catch { flash("❌ \(error.localizedDescription)") }
    }

    private func apply(_ shown: ConfigEdit) {
        guard let i = CodexHookInstaller.live else { return }
        do {
            if removing { try i.remove(shown); flash("Luna's hooks removed from Codex. hooks.json was backed up first.") }
            else { try i.install(shown); flash("Installed. Trust Luna's hooks when Codex next asks.") }
        } catch {
            flash("❌ \(error.localizedDescription)")
        }
        edit = nil
        refresh()
    }
}
#endif
