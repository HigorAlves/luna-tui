#if !APPSTORE
import SwiftUI
import LunaDesign
import AppKit
import ServiceManagement
import BuddyEngine

/// A step's frame: a mark or the buddy above, its title and one line, then its content.
private struct StepFrame<Mark: View, Content: View>: View {
    let title: String
    let line: String
    @ViewBuilder var mark: Mark
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 6) {
            mark
            Text(title).font(.system(size: 26, weight: .bold)).padding(.top, 6)
            Text(line).font(.system(size: 13.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 440).fixedSize(horizontal: false, vertical: true)
            content
        }
        .padding(.horizontal, 40)
    }
}

/// One line of a step's list: a status dot, a title and its grey line, and what to press.
private struct StepRow<Trailing: View>: View {
    var ready: Bool
    let title: String
    let line: String
    var badge: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(ready ? Color(hex: "#14C37C") : Color(hex: "#C7C7CF")).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 13))
                    if let badge {
                        Text(badge).font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 7).padding(.vertical, 1)
                            .foregroundStyle(SettingsTheme.accent)
                            .background(SettingsTheme.accent.opacity(0.14), in: .capsule)
                    }
                }
                Text(line).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

@MainActor private func stepAction(_ title: String, action: @escaping () -> Void) -> some View {
    Button(title, action: action).buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(SettingsTheme.accent)
}

@MainActor private func ready(_ text: String = "Ready") -> some View {
    Label(text, systemImage: "checkmark.circle.fill").font(.system(size: 12)).foregroundStyle(Color(hex: "#14C37C"))
        .labelStyle(.titleAndIcon)
}

// MARK: - Welcome

struct WelcomeStep: View {
    @Bindable var state: IslandState

    var body: some View {
        StepFrame(title: OnboardingStep.welcome.title,
                  line: "A little buddy in your notch that keeps an eye on your Claude Code sessions, your day and your pull requests. A couple of minutes to set it up.") {
            BuddyPreviewView(buddy: state.buddySettings.buddy, overrides: state.buddySettings.palettes[state.buddySettings.buddy] ?? [:])
                .frame(width: 130, height: 130).allowsHitTesting(false)
        } content: { EmptyView() }
    }
}

// MARK: - Make it yours

struct PersonalizeStep: View {
    @Bindable var state: IslandState
    @State private var loginItem = SMAppService.mainApp.status

    var body: some View {
        StepFrame(title: OnboardingStep.personalize.title, line: "It lives in the notch. This window's colours follow it.") {
            EmptyView()
        } content: {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                ForEach(BuddyID.allCases, id: \.self) { id in
                    SettingsSelectionCard(isSelected: id == state.buddySettings.buddy, action: { state.buddySettings.buddy = id }) {
                        VStack(spacing: 0) {
                            BuddyPreviewView(buddy: id, overrides: state.buddySettings.palettes[id] ?? [:])
                                .frame(width: 52, height: 52).allowsHitTesting(false)
                            Text(id.displayName).font(.system(size: 10.5, weight: .medium))
                        }
                        .padding(.vertical, 4)
                    }
                    .accessibilityLabel("\(id.displayName), \(id.kind)")
                }
            }
            .frame(maxWidth: 560).padding(.top, 12)
            SettingsCard {
                SettingsRow(title: "App icon", symbol: "app.dashed", subtitle: "What About and the Dock show.") {
                    Picker("App icon", selection: $state.appIcon) {
                        ForEach(AppIconChoice.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                }
                SettingsToggleRow(title: "Open at login", symbol: "power", subtitle: LoginItemStatus.note(loginItem) ?? "So the buddy is there when you start work.",
                                  isOn: Binding(get: { LoginItemStatus.isOn(loginItem) }, set: { openAtLogin($0) }))
            }
            .frame(maxWidth: 560).padding(.top, 6)
        }
        .onAppear { loginItem = SMAppService.mainApp.status }
    }

    /// The one write; what shows next is what macOS reports.
    private func openAtLogin(_ on: Bool) {
        let service = SMAppService.mainApp
        try? on ? service.register() : service.unregister()
        loginItem = service.status
    }
}

// MARK: - Agents

struct AgentsStep: View {
    @Bindable var state: IslandState
    @Environment(AssistantSignIn.self) private var signIn
    @Environment(ClaudePluginManager.self) private var mod
    @State private var copied: AssistantProvider?
    var apple: AppleAvailability = LiveAssistantSystem().apple

    var body: some View {
        StepFrame(title: OnboardingStep.agents.title, line: "Luna runs Claude Code and Codex on the sign-in you already have.") {
            EmptyView()
        } content: {
            SettingsCard {
                cli(.claude, name: "Claude Code")
                cli(.codex, name: "Codex")
                StepRow(ready: apple == .available, title: "Apple Intelligence", line: appleLine) {
                    if apple == .available { ready() } else { stepAction("Open Settings") { AssistantPane.openAppleIntelligenceSettings() } }
                }
                modRow
            }
            .frame(maxWidth: 520).padding(.top, 12)
            Text("An API key is optional: Settings → Agents.").font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.top, 4)
        }
        .task {
            signIn.refresh(maxAge: 0)
            await mod.refresh()
        }
    }

    private var appleLine: String {
        if case .unavailable(let why) = apple { return AssistantPane.status(why) }
        return "On this Mac, free and private."
    }

    private func cli(_ p: AssistantProvider, name: String) -> some View {
        let status = signIn.status[p] ?? .unknown
        return StepRow(ready: status.isSignedIn, title: name, line: AssistantPane.signInLine(status, p)) {
            if status.isSignedIn {
                ready()
            } else if status == .signedOut {
                stepAction(copied == p ? "Copied" : "Copy command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(AgentsPane.signInCommand(p), forType: .string)
                    copied = p
                }
            }
        }
    }

    private var modRow: some View {
        StepRow(ready: mod.installed != nil, title: "Luna mod for Claude Code", line: modLine, badge: mod.installed == nil ? "Recommended" : nil) {
            if mod.installed != nil {
                ready("Installed")
            } else if mod.isWorking {
                ProgressView().controlSize(.small)
            } else if case .noCLI = mod.status {
                EmptyView()
            } else {
                stepAction("Install") { Task { await mod.install() } }
            }
        }
    }

    private var modLine: String {
        if case .noCLI = mod.status { return "Needs Claude Code first." }
        return "Lets sessions in your terminal reach the notch."
    }
}

// MARK: - Permissions

struct PermissionsStep: View {
    let probe: OnboardingPermissionProbe
    /// Bumped when Luna comes forward again, so the badges are read fresh.
    @State private var refreshed = 0

    var body: some View {
        let _ = refreshed
        let now = OnboardingPermissions(granted: probe.granted())
        StepFrame(title: OnboardingStep.permissions.title, line: "Only what Luna uses, each from your click.") {
            EmptyView()
        } content: {
            SettingsCard {
                ForEach(OnboardingPermission.allCases, id: \.self) { p in
                    StepRow(ready: now.isGranted(p), title: p.title, line: p.why) {
                        if now.isGranted(p) { ready("Granted") } else {
                            stepAction("Grant…") { probe.request(p); recheckSoon() }
                        }
                    }
                }
            }
            .frame(maxWidth: 520).padding(.top, 12)
            Text(now.summary).font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.top, 4)
            Text("Back in Luna this updates by itself.").font(.system(size: 11)).foregroundStyle(.tertiary)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshed += 1 }
        .onDisappear { probe.hide() }
    }

    /// A system prompt answers without Luna leaving the front: look again a moment after it.
    private func recheckSoon() {
        Task { try? await Task.sleep(for: .seconds(1.5)); refreshed += 1 }
    }
}

// MARK: - Done

struct DoneStep: View {
    @Bindable var state: IslandState
    @Environment(FeatureFlags.self) private var flags

    /// The panes the last step offers for later, each once.
    static let setUpLater: [SettingsPane] = [.machine, .teams]

    private static let keys: [(String, String)] = [("⌘⇧B", "Luna's window"), ("⌃⌥O", "Open Chat"), ("⌃⌥V", "Talk to Chat (hold)")]

    var body: some View {
        StepFrame(title: OnboardingStep.done.title, line: "The buddy is in your notch. Hover it, or use the keys.") {
            BuddyPreviewView(buddy: state.buddySettings.buddy, state: .finished,
                             overrides: state.buddySettings.palettes[state.buddySettings.buddy] ?? [:])
                .frame(width: 110, height: 110).allowsHitTesting(false)
        } content: {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                ForEach(Self.keys, id: \.0) { key, what in
                    GridRow {
                        Text(key).font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(SettingsTheme.card, in: .rect(cornerRadius: 5))
                        Text(what).font(.system(size: 12.5))
                    }
                }
            }
            .padding(.top, 10)
            HStack(spacing: 4) {
                Text("Set up later:").foregroundStyle(.secondary)
                ForEach(Self.setUpLater, id: \.self) { pane in
                    if pane.isShown(labsUnlocked: true, isOn: { flags.isOn($0) }) { stepAction(pane.title) { state.openSettings(at: pane) } }
                }
            }
            .font(.system(size: 12)).padding(.top, 12)
        }
    }
}
#endif
