import Foundation
import LunaMachine

// MARK: - MachinePanes
// What Settings' Machine group reads and edits on the machine: one desk each
// (projects, the machine-wide area, the planner, budgets), on the connection's
// client (the App Store build's: the address and token kept). Nothing is asked
// until a pane shows; the stream's changes reach them through
// `MachineSettingsDomain`, and they forget what they read when it does.

@MainActor
enum MachinePanes {
    static let projects = ProjectDesk(client: client)
    /// Integrations → Machine's form: saved from its Save.
    static let machineWide = SettingsAreaDesk(.machine, client: client)
    /// Tickets & Planner's ticket budget, kept on Return: its own desk, so it never sends what the form above holds unsaved.
    static let ticketBudgets = SettingsAreaDesk(.machine, client: client)
    static let planner = SettingsAreaDesk(.planner, client: client)
    static let budgets = BudgetDesk(client: client)
    /// Storage: what Docker holds and a cleanup, and `settings/docker` saved from its Save.
    static let docker = DockerDesk(client: client)
    static let dockerSettings = SettingsAreaDesk(.docker, client: client)
    /// Integrations → GitHub's review bots: `settings/github` saved from its Save.
    static let githubSettings = SettingsAreaDesk(.github, client: client)

    /// The connection's own client, so its address and token are the ones set. The test host's reaches nothing.
    static func client() -> MachineClient {
        guard !HookServer.isTestHost else { return MachineClient(tokenPath: nil, tokens: { _ in nil }) }
        #if APPSTORE
        return MachineClient(tokens: MachineTokens.live).at(MachineEndpointSetting.live())
        #else
        return MachineConnection.shared.client
        #endif
    }

    /// Whether the group shows, and whether its panes can be changed now.
    static var groupState: MachineGroupState {
        #if APPSTORE
        let settings = MachineSettings.shared
        let failed: String? = if case .failed(let why) = settings.check { why } else { nil }
        return .asked(hasToken: settings.hasToken, failed: failed)
        #else
        let connection = MachineConnection.shared
        let status = connection.status
        let down: String? = if case .down(let why) = status { why } else { nil }
        return .of(isOff: status == .off, isLive: status == .live, down: down, failed: connection.problem?.words)
        #endif
    }

    /// A change on the stream, for whichever desk it is.
    static func heard(_ change: MachineChange) {
        projects.heard(change)
        machineWide.heard(change)
        ticketBudgets.heard(change)
        planner.heard(change)
        budgets.heard(change)
        dockerSettings.heard(change)
    }

    /// The machine is another, or nothing uses it: what was read goes.
    static func forget() {
        projects.forget()
        machineWide.forget()
        ticketBudgets.forget()
        planner.forget()
        budgets.forget()
        docker.forget()
        dockerSettings.forget()
    }
}

#if !APPSTORE
/// The Machine group's ear on the stream. It reads nothing at ready (each pane reads as it shows); it passes `project.changed`,
/// `settings.changed` and `budgets.changed` on.
@MainActor
final class MachineSettingsDomain: MachineDomain {
    func readAfterReady(_ listed: MachineClient.TaskList?) async throws {}
    func heard(_ message: StreamMessage) { if case .changed(let change) = message { MachinePanes.heard(change) } }
    func pinged() async {}
    func forget() { MachinePanes.forget() }
}
#endif
