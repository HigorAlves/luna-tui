import SwiftUI
import LunaDesign
import LunaCore
import AppKit

/// Settings → Assistant: the notch's chat. Which engine it uses, Private Cloud
/// for what does not fit on the Mac, Ask Luna's key, Chat's two keys, and how
/// Claude and Codex answer it: on an API key or on the subscription their CLI
/// is signed in to. Signing in and the keys themselves are in Settings → Agents.
struct AssistantPane: View {
    @Bindable var state: IslandState
    @Environment(AssistantSignIn.self) private var signInStore
    @Environment(HarnessSetup.self) private var harness
    @Environment(ActionHotkeys.self) private var hotkeys
    @Environment(SnapService.self) private var snap
    var flash: (String) -> Void
    /// Why the last combination recorded for each key was refused.
    @State private var conflicts: [ActionSettings.Key: String] = [:]
    /// What a recorder just caught, before it is checked and kept.
    @State private var recorded: [ActionSettings.Key: KeyboardShortcut] = [:]
    /// The system's answers, asked once as the pane opens; a snapshot passes its own.
    var apple: AppleAvailability = LiveAssistantSystem().apple
    var privateCloudSupported: Bool = AssistantPane.privateCloudSupported
    /// What the CLIs said of their sign-in; a snapshot passes its own.
    var signIn: [AssistantProvider: AssistantSignIn.Status]? = nil

    nonisolated static var privateCloudSupported: Bool {
        if #available(macOS 27, *) { true } else { false }
    }

    private static let engines: [ThemedSegment<AssistantPreference>] = AssistantPreference.allCases.map {
        ThemedSegment(id: $0, label: $0.displayName)
    }

    /// What the choice means, under it.
    nonisolated static func summary(of preference: AssistantPreference) -> String {
        switch preference {
        case .auto:
            "Apple Intelligence answers, on this Mac or in Apple's Private Cloud. Claude or Codex answers only when Apple Intelligence can't, or when you ask it to."
        case .onDevice:
            "Every message stays on this Mac. Nothing is sent anywhere."
        case .claude:
            "Every message goes to Claude, on your API key or your Claude subscription, with web search."
        case .codex:
            "Every message goes to Codex, on your OpenAI API key or your ChatGPT subscription."
        }
    }

    /// Why Apple Intelligence can't answer, beside its name.
    nonisolated static func status(_ reason: AppleUnavailable) -> String {
        switch reason {
        case .deviceNotEligible: "Not on this Mac"
        case .appleIntelligenceNotEnabled: "Turned off"
        case .modelNotReady: "Getting ready"
        }
    }

    /// System Settings → Apple Intelligence & Siri.
    static func openAppleIntelligenceSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Engine", symbol: "arrow.triangle.branch")
            SettingsCard {
                ThemedSegments(segments: Self.engines, selection: $state.assistantEngine)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                SettingsToggleRow(title: "Use Apple's Private Cloud for longer things", symbol: "cloud",
                                  subtitle: privateCloudSupported ? "In Auto, for what doesn't fit on this Mac." : "Needs macOS 27.",
                                  isOn: Binding(get: { privateCloudSupported && state.usePrivateCloud },
                                                set: { state.usePrivateCloud = $0 }))
                    .disabled(!privateCloudSupported || state.assistantEngine != .auto)
                appleStatus
            }
            SettingsFootnote(text: Self.summary(of: state.assistantEngine))

            askLuna

            provider(.claude)
            provider(.codex)
        }
        .task { signInStore.refresh(maxAge: 0) }
    }

    // MARK: - Claude and Codex

    private static let accesses: [ThemedSegment<AssistantAccess>] = AssistantAccess.allCases.map {
        ThemedSegment(id: $0, label: $0.displayName)
    }

    /// A provider's card: how the chat is paid for on it, then whether its key
    /// or its CLI's sign-in is there; both are set in Agents.
    private func provider(_ provider: AssistantProvider) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: provider.displayName, symbol: provider.engine.symbol)
                .padding(.top, 14)
            SettingsCard {
                #if !APPSTORE
                ThemedSegments(segments: Self.accesses, selection: $state.assistantAccounts[provider])
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                #endif
                if Self.access(state.assistantAccounts[provider]) == .apiKey {
                    let masked = harness.masked(provider)
                    SettingsRow(title: "\(provider.keyVendor) API key", symbol: "key") {
                        HStack(spacing: 10) {
                            Label(masked.map { "In the Keychain · \($0)" } ?? "Not set",
                                  systemImage: masked != nil ? "checkmark.circle.fill" : "exclamationmark.circle")
                                .font(.system(size: 12)).foregroundStyle(.secondary)
                            Button(masked == nil ? "Add in Agents" : "Edit in Agents") { state.openSettings(at: .agents) }.controlSize(.small)
                        }
                    }
                    if provider == .codex {
                        SettingsRow(title: "Model", symbol: "cpu") {
                            TextField(AssistantAccounts.defaultOpenAIModel, text: $state.assistantAccounts.openAIModel)
                                .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 160)
                        }
                    }
                } else {
                    let status = (signIn ?? signInStore.status)[provider] ?? .unknown
                    SettingsRow(title: provider.cliName, symbol: "terminal") {
                        HStack(spacing: 10) {
                            Label(Self.signInLine(status, provider), systemImage: status.isSignedIn ? "checkmark.circle.fill" : "exclamationmark.circle")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                            Button("Manage in Agents") { state.openSettings(at: .agents) }.controlSize(.small)
                        }
                    }
                }
            }
            SettingsFootnote(text: Self.footnote(provider, access: Self.access(state.assistantAccounts[provider])))
        }
    }

    /// The App Store build has no CLI to run: its providers are on a key.
    nonisolated static func access(_ chosen: AssistantAccess) -> AssistantAccess {
        #if APPSTORE
        .apiKey
        #else
        chosen
        #endif
    }

    /// What the CLI said, beside its name.
    nonisolated static func signInLine(_ status: AssistantSignIn.Status, _ provider: AssistantProvider) -> String {
        switch status {
        case .unknown: "Checking…"
        case .notInstalled: "Not installed"
        case .signedOut: "Not signed in · run `\(provider == .claude ? "claude" : "codex login")` in Terminal"
        case .signedIn(let plan): "Signed in · \(plan)"
        }
    }

    /// The key is Start on this Mac's · API choice's too.
    nonisolated static func sharedKey(_ provider: AssistantProvider) -> String {
        "The same key is \(provider == .claude ? "Claude Code" : "Codex") · API for tickets in Settings → Sessions → Start on this Mac, used there only for runs you set to it."
    }

    nonisolated static func footnote(_ provider: AssistantProvider, access: AssistantAccess) -> String {
        let when = "It answers only when chosen, or when you tap Ask \(provider.displayName)."
        switch (provider, access) {
        case (.claude, .apiKey):
            return "Optional. Claude reads PDFs and images and searches the web. \(when) Stored in your Keychain, never on disk; add or remove it in Settings → Agents. \(sharedKey(provider))"
        case (.codex, .apiKey):
            return "Optional. Codex answers through OpenAI's API, reads PDFs and images and searches the web; nothing is stored on OpenAI's side. \(when) Stored in your Keychain, never on disk; add or remove it in Settings → Agents. \(sharedKey(provider))"
        case (.claude, .subscription):
            return "Uses Claude Code's own sign-in, and counts against your Claude plan. Searches the web; reads text files. No CLAUDE.md, hooks or plugins load. \(when)"
        case (.codex, .subscription):
            return "Uses Codex's own sign-in, and counts against your ChatGPT plan. Reads text files and images, read-only. \(when)"
        }
    }

    // MARK: - Ask Luna and Chat's keys

    /// Hold the key and say it: on or off, and which key. The recorder holds
    /// every global shortcut while it listens (`KeyCapture`), Ask Luna's too.
    private var askLuna: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Ask Luna", symbol: "waveform").padding(.top, 14)
            SettingsCard {
                SettingsToggleRow(title: "Hold to ask", symbol: "mic",
                                  subtitle: "Arrange windows, put back a desk, park an app, start a focus.",
                                  isOn: $state.actions.askOn)
                if state.actions.askOn {
                    SettingsRow(title: "Shortcut", symbol: "command") {
                        ShortcutRecorderButton(flags: flags(.ask), code: code(.ask))
                    }
                }
            }
            // A key refused as it was recorded, then one macOS turned down, then what it does.
            SettingsFootnote(text: warning(.ask, status: hotkeys.ask.status)
                             ?? Self.askFootnote(shortcut: state.actions.askShortcut))
            SettingsFootnote(text: Self.privacyFootnote)

            SettingsSectionHeader(title: "Chat", symbol: "bubble.left").padding(.top, 14)
            SettingsCard {
                SettingsToggleRow(title: "Open Chat", symbol: "keyboard",
                                  subtitle: "From any app, ready to type.",
                                  isOn: $state.actions.chatOn)
                if state.actions.chatOn {
                    SettingsRow(title: "Shortcut", symbol: "command") {
                        ShortcutRecorderButton(flags: flags(.chat), code: code(.chat))
                    }
                }
                SettingsToggleRow(title: "Talk to Chat", symbol: "mic",
                                  subtitle: "Hold to type by voice into Chat's field.",
                                  isOn: $state.actions.talkOn)
                if state.actions.talkOn {
                    SettingsRow(title: "Shortcut", symbol: "command") {
                        ShortcutRecorderButton(flags: flags(.talk), code: code(.talk))
                    }
                }
            }
            SettingsFootnote(text: warning(.chat, status: hotkeys.chat.status)
                             ?? Self.chatFootnote(shortcut: state.actions.chatShortcut))
            SettingsFootnote(text: warning(.talk, status: hotkeys.talk.status)
                             ?? Self.talkFootnote(shortcut: state.actions.talkShortcut, ask: state.actions.askShortcut))
        }
        .onChange(of: recorded) { _, new in
            guard let (key, shortcut) = new.first else { return }
            recorded = [:]
            keep(shortcut, for: key)
        }
    }

    /// A key's warning: refused as it was recorded, else turned down by
    /// macOS or another app while on; nil when all is well.
    private func warning(_ key: ActionSettings.Key, status: IslandHotkey.Status) -> String? {
        let on = state.actions[keyPath: key.on]
        return (conflicts[key] ?? Self.conflict(owner: nil, status: on ? status : .off,
                                                shortcut: state.actions[keyPath: key.shortcut])).map { "⚠️ " + $0 }
    }

    /// The recorder writes the modifiers, then the key: both land in
    /// `recorded`, checked once whole.
    private func flags(_ key: ActionSettings.Key) -> Binding<UInt> {
        Binding(get: { current(key).modifiers.rawValue },
                set: { recorded = [key: KeyboardShortcut(keyCode: current(key).keyCode, modifiers: NSEvent.ModifierFlags(rawValue: $0))] })
    }

    private func code(_ key: ActionSettings.Key) -> Binding<UInt16> {
        Binding(get: { current(key).keyCode },
                set: { recorded = [key: KeyboardShortcut(keyCode: $0, modifiers: current(key).modifiers)] })
    }

    private func current(_ key: ActionSettings.Key) -> KeyboardShortcut {
        recorded[key] ?? state.actions[keyPath: key.shortcut]
    }

    /// Keeps a recorded key, unless a snapping command, a layout, the
    /// island's, Writing's or another of these keys has it: then it says
    /// whose, and the key stays as it was.
    private func keep(_ shortcut: KeyboardShortcut, for key: ActionSettings.Key) {
        let owner = Self.owner(of: shortcut, excluding: key.name, commands: snap.commands, layouts: snap.layouts,
                               others: SnapService.otherShortcuts(of: state))
        conflicts[key] = owner.flatMap { Self.conflict(owner: $0, status: .bound, shortcut: shortcut) }
        guard owner == nil else { return }
        state.actions[keyPath: key.shortcut] = shortcut
    }

    /// Who already has `shortcut`, as Ask Luna's refusal names them.
    nonisolated static func askOwner(of shortcut: KeyboardShortcut, commands: [SnapCommand], layouts: [SnapLayout],
                                     others: [NamedShortcut]) -> String? {
        owner(of: shortcut, excluding: ActionSettings.Key.ask.name, commands: commands, layouts: layouts, others: others)
    }

    /// Who already has `shortcut`, as a recorder's refusal names them: a
    /// snapping command or layout as Snapping's, the island's, Writing's and
    /// the other assistant keys by their own names. The recorder's own entry
    /// (`excluding`, by name) is never its rival.
    nonisolated static func owner(of shortcut: KeyboardShortcut, excluding name: String, commands: [SnapCommand],
                                  layouts: [SnapLayout], others: [NamedShortcut]) -> String? {
        let rivals = others.filter { $0.name != name }
        guard let owner = ActionSettings.owner(of: shortcut, commands: commands, layouts: layouts, others: rivals) else { return nil }
        let snapping = ActionSettings.owner(of: shortcut, commands: commands, layouts: layouts, others: []) != nil
        return snapping ? "Snapping's \(owner)" : owner
    }

    /// What Open Chat's key does.
    nonisolated static func chatFootnote(shortcut: KeyboardShortcut) -> String {
        "Press \(shortcut.display) to open Chat, ready to type."
    }

    /// What holding Talk to Chat's key does, that nothing is sent, and that
    /// ⌃⌥A does the same in Chat.
    nonisolated static func talkFootnote(shortcut: KeyboardShortcut, ask: KeyboardShortcut) -> String {
        "Hold \(shortcut.display) and talk: your words are typed into Chat's field. Nothing is sent until you press ↩. The microphone is on only while you hold the key. While Chat shows, \(ask.display) does the same."
    }

    /// Why Ask Luna's key can't be that one: who has it, or that macOS or
    /// another app does (the Carbon hotkey was refused); nil when it is free.
    nonisolated static func conflict(owner: String?, status: IslandHotkey.Status, shortcut: KeyboardShortcut) -> String? {
        if let owner { return "\(owner) already uses \(shortcut.display). Pick another." }
        return status == .taken ? "macOS or another app has this shortcut." : nil
    }

    /// What holding the key does, and that nothing moves unasked.
    nonisolated static func askFootnote(shortcut: KeyboardShortcut) -> String {
        let line = "Hold \(shortcut.display) and say what you want: “put Safari on the left”, “arrange my windows”, “focus for 50 minutes”. Nothing moves until you press Move them."
        #if APPSTORE
        return line + " Moving windows needs Luna's direct build."
        #else
        return line
        #endif
    }

    /// When the chat reads a window, and what it never reads.
    nonisolated static let privacyFootnote = "Luna reads the window in front only when you ask: when you drop your buddy on it, open Chat on it, or say “this”. Never password fields or the apps in Settings → Writing → Never read. Nothing is kept."

    /// Whether Apple Intelligence can answer, and what to do when it can't.
    private var appleStatus: some View {
        SettingsRow(title: "Apple Intelligence", symbol: "apple.intelligence") {
            switch apple {
            case .available:
                Label("Ready", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            case .unavailable(let reason):
                HStack(spacing: 8) {
                    Text(Self.status(reason))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    if AssistantUnavailable.apple(reason).action == .openSystemSettings {
                        Button("Open System Settings…", action: Self.openAppleIntelligenceSettings)
                            .controlSize(.small)
                    }
                }
            }
        }
    }
}
