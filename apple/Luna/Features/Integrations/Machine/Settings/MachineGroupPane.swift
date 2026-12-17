import SwiftUI
import LunaMachine
import BuddyEngine

/// A pane of Settings' Machine group: what it is on the machine, and, while the machine can't be reached,
/// the same pane off with the reason above it (nothing can be changed, what was read stays). With no machine
/// set up (it was taken away while the pane showed), one line and the way to Integrations → Machine.
struct MachineGroupPane: View {
    let pane: SettingsPane
    let state: MachineGroupState
    var flash: (String) -> Void = { _ in }
    var open: (SettingsPane) -> Void = { _ in }
    @Environment(IslandState.self) private var island

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if state == .hidden {
                MachineConnectCard(subject: "These settings", plural: true, layout: .row, open: { open(.machine) })
            } else {
                if let off = state.off { MachineAwayStrip(off: off, detail: state.detail) }
                content.disabled(state.off != nil)
                // This Mac's own: never off with the machine.
                onThisMac
            }
        }
    }

    @ViewBuilder private var onThisMac: some View {
        @Bindable var app = island
        switch pane {
        case .machineGitHub: MachineGitHubAlerts(alerts: $app.githubAlerts)
        default: EmptyView()
        }
    }

    @ViewBuilder private var content: some View {
        switch pane {
        case .machineGitHub: MachineGitHubPane(flash: flash)
        case .machineJira: MachineJiraPane()
        case .machineSlack: MachineSlackPane(flash: flash)
        case .projects: ProjectsPane(desk: MachinePanes.projects, budgets: MachinePanes.budgets, off: state.off)
        case .machineTickets: MachineTicketsPane(desk: MachinePanes.planner)
        case .machineInbox: MachineInboxPane()
        case .budgets: BudgetsPane(desk: MachinePanes.budgets, projects: MachinePanes.projects)
        case .storage: StoragePane(desk: MachinePanes.docker, settings: MachinePanes.dockerSettings)
        default: EmptyView()
        }
    }
}

/// While the machine can't be reached: the reason, its words, and that it comes back by itself.
struct MachineAwayStrip: View {
    let off: String
    let detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(InspectorInk.approval).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(off).font(.system(size: 12.5, weight: .semibold))
                Text([detail, "What was read last is shown; Luna tries again by itself."].compactMap { $0 }.joined(separator: " "))
                    .font(.system(size: 11.5)).foregroundStyle(GitInk.strong).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(InspectorInk.state(.approval).opacity(0.13), in: .rect(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
