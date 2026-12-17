import SwiftUI
import LunaMachine
import LunaDesign

// Settings → Machine's panes for GitHub, Jira, Slack and the Inbox; what is this Mac's own is marked "On this Mac".

/// Settings → Integrations → GitHub: whether the machine reads, its accounts, their last reads, each owner's and
/// repository's account; on this Mac, what the buddy says of pull requests.
struct MachineGitHubPane: View {
    var flash: (String) -> Void = { _ in }
    #if !APPSTORE
    @Environment(MachineConnection.self) private var connection
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MachinePaneLead(text: "The accounts the Harness reads and acts on GitHub with, and the account each repository is read as.")
            #if APPSTORE
            MachineCredentialsCard(desk: MachineCredentials.github, title: "Accounts on the Harness", symbol: "person.2", place: MachineCredentialWords.place(MachinePanes.client().endpoint), flash: flash)
            #else
            MachineGitHubAccounts(flash: flash, desk: MachineCredentials.github, github: connection.github)
            #endif
            MachineReviewBots(settings: MachinePanes.githubSettings)
        }
    }
}

/// The review bots the Harness trusts on every repository (`settings/github` `trustedBots`): their comments are answered
/// and fixed like a teammate's, and their approval settles a fix the Harness pushed. Saved from Save, as the other areas.
struct MachineReviewBots: View {
    let settings: SettingsAreaDesk

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsSectionHeader(title: "Review bots", symbol: "checkmark.bubble").padding(.top, 6)
            SettingsCard {
                SettingsRow(title: "Bots to trust", symbol: "person.badge.shield.checkmark",
                            subtitle: "Their review comments are answered and fixed like a teammate's, and their approval settles a fix the Harness pushed. The Harness never merges by itself on a bot's approval.") {
                    MachineTokensField(label: "Review bots", values: GitHubSettingsValues(values: settings.shown).trustedBots, placeholder: "coderabbitai", mono: true) { list in
                        settings.edit { v in
                            var g = GitHubSettingsValues(values: v)
                            g.trustedBots = []
                            list.forEach { g.add($0) }
                            v = g.values
                        }
                    }
                }
            }
            .disabled(!settings.isRead || settings.isSaving)
            MachineSaveBar(isDirty: settings.isDirty, isSaving: settings.isSaving, notice: settings.notice, problem: settings.problem,
                           discard: { settings.discard() }, save: { Task { await settings.save() } })
        }
        .task { if !settings.isRead { await settings.load() } }
    }
}

/// On this Mac: what the buddy says of pull requests (`Preference.githubAlerts`, as before).
struct MachineGitHubAlerts: View {
    @Binding var alerts: GitHubAlertSettings

    nonisolated static let sums: [(String, TimeInterval)] = [("Off", 0), ("Every hour", 3600), ("Every 2 hours", 7200), ("Every 4 hours", 14400)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            OnThisMacHeader(title: "Your buddy tells you when", symbol: "bell")
            SettingsCard {
                SettingsToggleRow(title: "Someone asks for your review", symbol: "person.crop.circle.badge.questionmark", isOn: $alerts.reviewRequests)
                SettingsToggleRow(title: "Checks fail on your PR", symbol: "xmark.circle", isOn: $alerts.checksFailed)
                SettingsToggleRow(title: "Checks pass again after failing", symbol: "checkmark.circle", isOn: $alerts.checksFixed)
                SettingsToggleRow(title: "Your PR is approved and green", symbol: "arrow.triangle.merge", isOn: $alerts.readyToMerge)
                SettingsToggleRow(title: "Changes are requested on your PR", symbol: "pencil.and.list.clipboard", isOn: $alerts.changesRequested)
                SettingsRow(title: "Sum up what's waiting", symbol: "clock", subtitle: "\"3 PRs are waiting for your review · 1 of your PRs has failing checks\"") {
                    ChatValueMenu(label: "Sum up", value: Self.sums.first { $0.1 == alerts.digestEvery }?.0 ?? "Off", choices: Self.sums, boxed: true) { alerts.digestEvery = $0 }
                        .font(.system(size: 12))
                }
            }
            SettingsFootnote(text: "Kept on this Mac only: another Mac connected to the same Harness keeps its own.")
        }
        .padding(.top, 6)
    }
}

/// "On this Mac" before a section's title: kept here, not on the machine.
struct OnThisMacHeader: View {
    let title: String
    var symbol: String = "desktopcomputer"
    var body: some View {
        HStack(spacing: 6) {
            SettingsSectionHeader(title: title, symbol: symbol)
            Text("On this Mac").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(Color.primary.opacity(0.06), in: Capsule())
        }
    }
}

/// The pane's sentence under its title.
struct MachinePaneLead: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Settings → Integrations → Jira: its sites, what it asks and makes by itself. Each project's mapping is in its modal.
struct MachineJiraPane: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MachinePaneLead(text: "The Jira sites the Harness reads and writes, and what it asks and makes there by itself.")
            #if APPSTORE
            MachineCredentialsCard(desk: MachineCredentials.jira, title: "Sites", symbol: "link", place: MachineCredentialWords.place(MachinePanes.client().endpoint), flash: { _ in })
            #else
            MachineJiraSettings()
            #endif
        }
    }
}

/// Settings → Chat → Slack: its workspaces, what it reads, its rules and its watches.
struct MachineSlackPane: View {
    var flash: (String) -> Void = { _ in }
    @State private var watching = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MachinePaneLead(text: "The Slack workspaces the Harness reads, how it sorts what comes in, and what it watches for you.")
            #if APPSTORE
            MachineCredentialsCard(desk: MachineCredentials.slack, title: "Slack workspaces", symbol: "bubble.left", place: MachineCredentialWords.place(MachinePanes.client().endpoint), flash: flash)
            #else
            MachineSlackSettings(flash: flash)
            SettingsCard {
                SettingsRow(title: "Watches", symbol: "eye", subtitle: "User groups, words and channels the Harness reads for you besides mentions and DMs.") {
                    Button("Edit…") { watching = true }.buttonStyle(InspectorButtonStyle(tone: .grey))
                }
            }
            #endif
        }
        #if !APPSTORE
        .sheet(isPresented: $watching) { SlackWatchesSheet(slack: .shared, close: { watching = false }) }
        #endif
    }
}

/// Settings → Machine → Inbox: whether the machine notices what needs you, and of what.
struct MachineInboxPane: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MachinePaneLead(text: "What the Harness lists as needing you, and which of it the buddy says.")
            #if APPSTORE
            SettingsFootnote(text: "The buddy says the Harness's notices in Luna's direct build.")
            #else
            MachineInboxSettings()
            #endif
        }
    }
}
