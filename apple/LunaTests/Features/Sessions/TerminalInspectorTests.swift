import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A terminal session's inspector, within what the mod forwards, and which
/// pull request a session calls its own.
struct TerminalInspectorTests {
    private func task(state: BotState = .working) -> AgentTask {
        var t = AgentTask(id: "claude_abc", name: "itafest", color: "#000", state: state,
                          steps: ["Edit · README.md", "Run · gh pr create --fill", "Write · notes.md", "Edit · README.md"],
                          source: .claudeCode, permissionMode: "acceptEdits")
        t.terminalBundleId = "com.mitchellh.ghostty"
        t.model = "Opus"
        return t
    }

    @Test func itNamesWhereAndHowTheSessionRuns() {
        #expect(TerminalFacts.identity(for: task()) == "In Ghostty · Opus · Accept edits")
        var bare = task(); bare.terminalBundleId = nil; bare.model = nil; bare.permissionMode = nil
        #expect(TerminalFacts.identity(for: bare) == "In your terminal")
        #expect(TerminalFacts.stateLabel(.thinking) == "Working")
        #expect(TerminalFacts.stateLabel(.approval) == "Needs approval")
        #expect(TerminalFacts.stateLabel(.idle) == "Idle")
    }

    /// Names only, each once; and no PR tab, since no session of Luna's opened one.
    @Test func itListsNamesAndHasNoPullTab() {
        #expect(TerminalFacts.files(from: task().steps) == ["README.md", "notes.md"])
        #expect(TerminalFacts.commands(from: task().steps) == ["gh pr create --fill"])
        #expect(TerminalFacts.tabs == [.changes, .shell, .session])
    }

    /// The branch's pull request is labelled as the branch's; the one the
    /// session opened or linked is its own.
    @Test func aBranchPullRequestIsNotCalledTheSessions() throws {
        let pr = try #require(SessionPullRequest.parse(Data(SessionPullRequestTests.json.utf8)))
        #expect(SessionPullRequest.isOwn(pr, linked: URL(string: "https://github.com/o/luna-notch/pull/29")))
        #expect(!SessionPullRequest.isOwn(pr, linked: nil))
        #expect(!SessionPullRequest.isOwn(pr, linked: URL(string: "https://github.com/o/luna-notch/pull/30")))
        #expect(InspectorTab.pull.title(pullRequest: 29, ownPullRequest: true) == "PR #29")
        #expect(InspectorTab.pull.title(pullRequest: 29, ownPullRequest: false) == "Branch PR #29")
    }

    @Test func aPullRequestTheSessionOpenedIsReadOffGhsOutput() {
        let out = "Creating pull request for docs/x into main\n\nhttps://github.com/HigorAlves/itafest/pull/70\n"
        #expect(SessionPullRequest.createdURL(command: "gh pr create --fill", output: out)?.absoluteString
                == "https://github.com/HigorAlves/itafest/pull/70")
        #expect(SessionPullRequest.createdURL(command: "gh pr view 70", output: out) == nil, "only a PR it created")
        #expect(SessionPullRequest.createdURL(command: "gh pr create", output: "no link") == nil)
    }
}
