import Foundation
import LunaMachine
@testable import Luna
import LunaCore
import LunaDesign

/// The machine's Jira as a test scripts it: what was asked, in order.
@MainActor
final class StubJiraMachine: JiraMachine {
    var offline: String?
    var asked: [String] = []
    var issues: [String: JiraIssue] = [:]
    var found: [JiraIssue] = []
    var moves: [MachineJiraTransition] = []
    var imported: Result<JiraImported, any Error> = .failure(CancellationError())
    var finished: JiraImported?
    var keys: [String] = []

    func refresh() async { asked.append("refresh") }
    func issue(_ ref: JiraRef) async throws -> JiraIssue {
        asked.append("issue \(ref.id)")
        guard let issue = issues[ref.id] else { throw MachineError.api(status: 404, code: "no_issue", message: "Jira has no issue \(ref.key)") }
        return issue
    }
    func search(_ text: String, site: String?) async throws -> [JiraIssue] { asked.append("search \(text) \(site ?? "*")"); return found }
    func transitions(_ ref: JiraRef) async throws -> [MachineJiraTransition] { moves }
    func move(_ ref: JiraRef, transition: String, fields: [String: String], key: String) async throws -> JiraIssue { try await issue(ref) }
    func comment(_ markdown: String, on ref: JiraRef, key: String) async throws { asked.append("comment \(ref.id)"); keys.append(key) }
    func issueTypes(site: String, project: String) async throws -> [String] { ["Task", "Bug"] }
    func create(_ issue: MachineJiraNewIssue, key: String) async throws -> JiraIssue {
        asked.append("create \(issue.site)/\(issue.project)")
        return JiraIssue(key: issue.project + "-1", url: "", summary: issue.summary, description: issue.description, site: issue.site)
    }
    func link(_ ref: JiraRef, ticket: UUID) async throws { asked.append("link \(ref.id)") }
    func unlink(ticket: UUID) async throws { asked.append("unlink") }
    func importIssue(_ ref: JiraRef, edit: JiraImportEdit, start: Bool, key: String) async throws -> JiraImported {
        asked.append("import \(ref.id) \(edit.title)\(start ? " start" : "")")
        keys.append(key)
        return try imported.get()
    }
    func finish(_ made: JiraImported, edit: JiraImportEdit, start: Bool) async -> JiraImported {
        asked.append("finish\(start ? " start" : "")")
        return finished ?? made
    }
}
