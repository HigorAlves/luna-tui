import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// A project's Jira as the machine has it, its link on a ticket, its keys and branches.
struct JiraSettingsTests {
    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    // MARK: - Settings

    @Test func aProjectsSettingsStartAsTheDefaultPatternAndNothingTakenIn() {
        let s = JiraProjectSettings()
        #expect(s.projectKey.isEmpty && !s.isLinked && !s.takesIn)
        #expect(s.branch == "{type}/{key}")
        #expect(s.statuses.isEmpty)
    }

    @Test func intakeNeverMovesItsIssueAndABlankStatusIsDontMove() {
        var s = JiraProjectSettings(projectKey: "PLAT")
        s.setStatus("Backlog", for: .intake)
        #expect(s.status(for: .intake) == nil)
        s.setStatus("  In Review ", for: .verify)
        #expect(s.status(for: .verify) == "In Review")
        s.setStatus("", for: .verify)
        #expect(s.status(for: .verify) == nil)
        #expect(s.statuses.isEmpty)
    }

    @Test func theStagesAreTheBoardsEightAndTheRunsTwo() {
        #expect(JiraStage.allCases.count == 10)
        for stage in BoardStage.allCases { #expect(JiraStage(stage).name == stage.name) }
        #expect(JiraStage.waiting.name == "Waiting on you")
        #expect(JiraStage.blocked.name == "Run blocked")
    }

    // MARK: - The link on a ticket

    @Test func aBoardTaskSavedBeforeJiraReadsWithNoLink() throws {
        let old = #"{"id":"6F1C1D2A-1111-2222-3333-444455556666","number":3,"title":"Old","columnId":"build","order":1}"#
        let task = try decode(BoardTask.self, old)
        #expect(task.jira == nil)
        #expect(task.title == "Old")
    }

    @Test func aBoardTasksLinkRoundTripsAndOneThatCantBeReadIsNoLink() throws {
        var task = BoardTask(number: 1, title: "Notch keeps asking", columnId: BoardStage.ship.rawValue, order: 0)
        let link = JiraLink(key: "PLAT-412", url: "https://acme.atlassian.net/browse/PLAT-412", issueType: "Bug",
                            status: "In Review", priority: "High", dueAt: "2026-11-01")
        task.jira = link
        #expect(try JSONDecoder().decode(BoardTask.self, from: JSONEncoder().encode(task)).jira == link)

        let broken = #"{"id":"6F1C1D2A-1111-2222-3333-444455556666","number":3,"title":"Odd","columnId":"build","order":1,"jira":{"url":7}}"#
        let read = try decode(BoardTask.self, broken)
        #expect(read.jira == nil, "a link with no key is no link")
        #expect(read.title == "Odd", "and the task is kept")
    }

    @Test func aLinkAnOlderLunaWroteWithItsSyncHistoryStillReads() throws {
        let json = #"{"key":"PLAT-1","blocked":{"wanted":"x","why":"y","at":0},"log":[{"kind":"commented","at":0,"text":"hi"}],"syncedAt":0}"#
        let read = try decode(JiraLink.self, json)
        #expect(read.key == "PLAT-1" && read.url == "")
    }

    // MARK: - Keys

    @Test func keysAreLunaTuisShape() {
        #expect(JiraKey.isValid("PLAT-412"))
        #expect(JiraKey.isValid("A1_B-7"))
        #expect(!JiraKey.isValid("plat-412"))
        #expect(!JiraKey.isValid("P-1"), "a project key has two characters at least")
        #expect(!JiraKey.isValid("PLAT"))
        #expect(JiraKey.isProjectKey("PLAT") && !JiraKey.isProjectKey("PLAT-1"))
        #expect(JiraKey.project(of: "PLAT-412") == "PLAT")
    }

    // MARK: - Branches

    @Test func aBranchIsNamedAsLunaTuiNamesIt() {
        #expect(JiraBranch.name("{type}/{key}", issueType: "Bug", key: "PLAT-412") == "bug/PLAT-412")
        #expect(JiraBranch.name("{type}/{key}", issueType: "Tech Debt", key: "PLAT-1") == "tech-debt/PLAT-1")
        #expect(JiraBranch.name("{type}/{key}", issueType: nil, key: "PLAT-1") == "task/PLAT-1")
        #expect(JiraBranch.name("{key}-{slug}", issueType: nil, key: "PLAT-1", title: "Notch: keeps asking!") == "PLAT-1-notch-keeps-asking")
        #expect(JiraBranch.name("/{key}//x y~", issueType: nil, key: "PLAT-1") == "PLAT-1/x-y-")
        #expect(JiraBranch.name("{id}..{key}", issueType: nil, key: "K-1", id: "a1b2c3d4e5f6") == "a1b2c3d4.K-1")
        #expect(JiraBranch.slug(String(repeating: "word ", count: 20)).count <= 40)
        #expect(JiraBranch.slug("!!!") == "task")
        #expect(JiraBranch.problem("{type}/{key}") == nil)
        #expect(JiraBranch.problem("{id}") == nil)
        #expect(JiraBranch.problem("{type}/{slug}") != nil)
        #expect(JiraBranch.problem("{key}/{nope}") == "{nope} isn't one of {type} {key} {slug} {route} {id}")
    }

    @Test func aLinkedTicketsBranchAndPullRequestAreNamedFromItsIssue() {
        var task = BoardTask(number: 1, title: "Notch keeps asking", columnId: BoardStage.build.rawValue, order: 0)
        #expect(JiraBranch.name(for: task, pattern: "{type}/{key}") == nil, "no issue, no name")
        task.jira = JiraLink(key: "PLAT-412", url: "https://acme.atlassian.net/browse/PLAT-412", issueType: "Bug")
        #expect(JiraBranch.name(for: task, pattern: "{type}/{key}") == "bug/PLAT-412")
        #expect(JiraBranch.name(for: task, pattern: "{type}/{slug}") == nil, "a pattern with no key or id can't be used")
        #expect(JiraBranch.name(for: task, pattern: "{type}/{key}", existing: ["bug/PLAT-412"])?.hasPrefix("bug/PLAT-412-") == true)
        #expect(JiraBranch.pullRequestTitle("Fix it", for: task) == "PLAT-412: Fix it")
        #expect(JiraBranch.pullRequestTitle("PLAT-412 fix", for: task) == "PLAT-412 fix")
        let body = JiraBranch.pullRequestBody("Done.", for: task)
        #expect(body == "Done.\n\nJira: https://acme.atlassian.net/browse/PLAT-412" && JiraBranch.pullRequestBody(body, for: task) == body)
    }
}
