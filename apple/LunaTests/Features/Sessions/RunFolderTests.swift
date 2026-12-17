import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Where a ticket's run works (Labs: Session tools): the project's folder, or
/// a worktree of its own beside the repository, per the project's setting.
@Suite struct RunFolderTests {
    private let repo = URL(fileURLWithPath: "/w/luna-notch")

    private func task(_ title: String = "Tighten the hook state") -> BoardTask {
        BoardTask(number: 42, title: title, columnId: BoardStage.plan.rawValue, order: 0)
    }

    @Test func eachSettingDecidesWhetherARunGetsAWorktree() {
        #expect(RunFolder.usesWorktree(.always, busy: false))
        #expect(RunFolder.usesWorktree(.always, busy: true))
        #expect(!RunFolder.usesWorktree(.whenBusy, busy: false))
        #expect(RunFolder.usesWorktree(.whenBusy, busy: true), "another run of the project is working")
        #expect(!RunFolder.usesWorktree(.never, busy: true))
        #expect(RunWorktree.default == .whenBusy)
    }

    @Test func aProjectWithNoSettingIsWhenBusyAndOldBoardsReadIt() throws {
        let p = BoardProject(name: "luna-notch")
        #expect(p.runWorktree == .whenBusy)
        let json = #"{"id":"\#(UUID().uuidString)","name":"luna-notch"}"#
        let decoded = try JSONDecoder().decode(BoardProject.self, from: Data(json.utf8))
        #expect(decoded.runWorktree == .whenBusy)
        let odd = #"{"id":"\#(UUID().uuidString)","name":"x","runWorktree":"sometimes"}"#
        #expect(try JSONDecoder().decode(BoardProject.self, from: Data(odd.utf8)).runWorktree == .whenBusy, "a newer Luna's value reads as the default")
    }

    @Test func thePathIsBesideTheRepositoryAndTheBranchIsLunas() {
        let w = RunFolder.worktree(repo: repo, key: "LUNA-42", task: task(), jiraPattern: nil, branches: [], exists: { _ in false })
        #expect(w.folder.path == "/w/luna-notch-worktrees/luna-42-tighten-the-hook-state")
        #expect(w.branch == "luna/luna-42-tighten-the-hook-state")
        #expect(w.name == "luna-42-tighten-the-hook-state")
        #expect(w.args == ["-C", "/w/luna-notch", "worktree", "add", "-b", "luna/luna-42-tighten-the-hook-state", "--",
                           "/w/luna-notch-worktrees/luna-42-tighten-the-hook-state"])
    }

    @Test func aLongTitleIsCutAndATicketWithNoKeyUsesItsId() {
        let t = task(String(repeating: "word ", count: 30))
        let w = RunFolder.worktree(repo: repo, key: nil, task: t, jiraPattern: nil, branches: [], exists: { _ in false })
        let id = String(t.id.uuidString.lowercased().prefix(8))
        #expect(w.name.hasPrefix("\(id)-word-word"))
        #expect(w.name.count <= 48)
        #expect(!w.name.hasSuffix("-"))
    }

    @Test func aJiraLinkedTicketTakesItsIssuesBranch() {
        var t = task()
        t.jira = JiraLink(key: "PLAT-412", url: "https://acme.atlassian.net/browse/PLAT-412", issueType: "Bug")
        let w = RunFolder.worktree(repo: repo, key: "LUNA-42", task: t, jiraPattern: "{type}/{key}", branches: [], exists: { _ in false })
        #expect(w.branch == "bug/PLAT-412")
        #expect(w.name == "luna-42-tighten-the-hook-state", "the folder stays the ticket's")
        let unusable = RunFolder.worktree(repo: repo, key: "LUNA-42", task: t, jiraPattern: "{type}/{slug}", branches: [], exists: { _ in false })
        #expect(unusable.branch == "luna/luna-42-tighten-the-hook-state", "a pattern Jira can't use falls back to Luna's")
    }

    @Test func aClashTakesDashTwoThenThree() {
        let taken = "/w/luna-notch-worktrees/luna-42-tighten-the-hook-state"
        let w = RunFolder.worktree(repo: repo, key: "LUNA-42", task: task(), jiraPattern: nil,
                                   branches: ["main", "luna/luna-42-tighten-the-hook-state"], exists: { $0.path == taken })
        #expect(w.folder.path == taken + "-2")
        #expect(w.branch == "luna/luna-42-tighten-the-hook-state-2")
        let w3 = RunFolder.worktree(repo: repo, key: "LUNA-42", task: task(), jiraPattern: nil,
                                    branches: ["luna/luna-42-tighten-the-hook-state-2"],
                                    exists: { $0.path == taken || $0.path == taken + "-2" })
        #expect(w3.name == "luna-42-tighten-the-hook-state-3")
        #expect(w3.branch == "luna/luna-42-tighten-the-hook-state-3")
    }

    @Test func startsLineNamesTheFolder() {
        let w = RunFolder.worktree(repo: repo, key: "LUNA-42", task: task(), jiraPattern: nil, branches: [], exists: { _ in false })
        #expect(RunFolder.line(.worktree(w)) == "luna-notch-worktrees/luna-42-tighten-the-hook-state")
        #expect(RunFolder.line(.project(repo)) == nil, "the project's own folder says nothing, as before")
        #expect(RunFolder.place(.project(repo)).path == "/w/luna-notch")
        #expect(RunFolder.place(.worktree(w)) == w.folder)
    }

    @Test func offOrInTheTestHostTheRunStaysInTheProject() {
        #expect(!RunFolder.enabled(flag: false, testHost: false, direct: true))
        #expect(!RunFolder.enabled(flag: true, testHost: true, direct: true))
        #expect(!RunFolder.enabled(flag: true, testHost: false, direct: false), "the App Store build starts nothing")
        #expect(RunFolder.enabled(flag: true, testHost: false, direct: true))
    }
}
