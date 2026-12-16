import Foundation
import LunaMachine
import Observation

// MARK: - JiraPicks
// What a project's Jira tab picks from, read from the Harness while the tab
// shows: the connected sites, each repo's Jira (for "Also used by"), the picked
// site's projects and the picked project's statuses. A list that could not be
// read stays nil, and the tab keeps its text field for it.

@MainActor @Observable
final class JiraPicks {
    private(set) var sites: [String]?
    private(set) var maps: [MachineJiraRepoMap]?
    private(set) var projects: [MachineJiraProject]?
    private(set) var statuses: [MachineJiraStatusName]?
    @ObservationIgnored private let client: @MainActor () -> MachineClient

    init(client: @escaping @MainActor () -> MachineClient = MachinePanes.client) { self.client = client }

    func readSites() async {
        sites = try? await client().jiraStatus().sites.map(\.site)
        maps = try? await client().jiraRepoMapping()
    }

    func readProjects(site: String?) async {
        projects = nil
        guard let site, !site.isEmpty else { return }
        projects = try? await client().jiraProjects(site: site)
    }

    func readStatuses(site: String?, project: String?) async {
        statuses = nil
        guard let site, let project, !site.isEmpty, !project.isEmpty else { return }
        statuses = try? await client().jiraStatuses(site: site, project: project)
    }
}
