import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The PR tab's reading of `gh api graphql`, what blocks a pull request, and
/// the jobs it puts in the composer.
struct SessionPullRequestTests {
    static let json = #"""
    {"data":{"resource":{"number":29,"title":"fix(mod): the notch lets go when the terminal answers","url":"https://github.com/o/luna-notch/pull/29",
      "isDraft":false,"state":"OPEN","baseRefName":"refactor/claude-control-protocol","headRefName":"fix/hook-state",
      "reviewDecision":"CHANGES_REQUESTED","mergeable":"MERGEABLE",
      "commits":{"nodes":[{"commit":{"statusCheckRollup":{"contexts":{"nodes":[
        {"__typename":"CheckRun","name":"build · mod tests (2.1.287)","status":"COMPLETED","conclusion":"FAILURE","detailsUrl":"https://github.com/o/r/actions/runs/1"},
        {"__typename":"CheckRun","name":"build · app","status":"COMPLETED","conclusion":"SUCCESS","detailsUrl":null},
        {"__typename":"CheckRun","name":"site","status":"IN_PROGRESS","conclusion":null},
        {"__typename":"CheckRun","name":"optional","status":"COMPLETED","conclusion":"SKIPPED"},
        {"__typename":"StatusContext","context":"cla","state":"SUCCESS","targetUrl":"https://cla"}]}}}}]},
      "reviewThreads":{"nodes":[
        {"isResolved":false,"path":"apple/Luna/Services/HookServer.swift","line":457,"comments":{"nodes":[{"author":{"login":"jrocha"},"body":"What clears the pause?"}]}},
        {"isResolved":true,"path":"x","line":1,"comments":{"nodes":[{"author":{"login":"a"},"body":"done"}]}},
        {"isResolved":false,"path":"plugin/luna/hooks/register.js","line":null,"comments":{"nodes":[{"author":null,"body":" Bump the version. "}]}}]}
    }}}
    """#

    private var pr: SessionPullRequest { SessionPullRequest.parse(Data(Self.json.utf8))! }

    @Test func readsTheBranchesChecksAndOpenThreads() throws {
        let pr = try #require(SessionPullRequest.parse(Data(Self.json.utf8)))
        #expect(pr.number == 29 && pr.isOpen && !pr.isDraft)
        #expect(pr.head == "fix/hook-state" && pr.base == "refactor/claude-control-protocol")
        #expect(pr.checks.map(\.state) == [.failed, .passed, .running, .skipped, .passed])
        #expect(pr.failing.map(\.name) == ["build · mod tests (2.1.287)"])
        #expect(pr.threads.count == 2, "a resolved thread is left out")
        #expect(pr.threads[0].place == "HookServer.swift:457")
        #expect(pr.threads[1].author == "someone" && pr.threads[1].body == "Bump the version.")
        #expect(SessionPullRequest.parse(Data(#"{"data":{"resource":null}}"#.utf8)) == nil)
    }

    @Test func blockersAndToneSayWhatStopsIt() {
        #expect(pr.blockers == ["changes requested", "a check is red"])
        #expect(pr.tone == .blocked)
        let draft = SessionPullRequest(number: 1, title: "", url: pr.url, isDraft: true, isOpen: true, base: "main", head: "x",
                                       review: .none, hasConflicts: false, checks: [], threads: [])
        #expect(draft.tone == .draft && draft.blockers == ["a draft"])
        let ready = SessionPullRequest(number: 1, title: "", url: pr.url, isDraft: false, isOpen: true, base: "main", head: "x",
                                       review: .approved, hasConflicts: false, checks: [.init(name: "a", state: .passed, url: nil)], threads: [])
        #expect(ready.tone == .ready && ready.blockers.isEmpty)
    }

    @Test func theJobsNameWhatToDo() {
        #expect(SessionPullRequest.fixChecksJob(pr).hasPrefix("On PR #29, the check build · mod tests (2.1.287) failed."))
        let answer = SessionPullRequest.answerThreadsJob(pr)
        #expect(answer.contains("1. jrocha on apple/Luna/Services/HookServer.swift:457: What clears the pause?"))
        #expect(answer.contains("2. someone on plugin/luna/hooks/register.js: Bump the version."))
        #expect(SessionPullRequest.readyArgs(url: pr.url) == ["pr", "ready", "https://github.com/o/luna-notch/pull/29"])
        #expect(SessionPullRequest.graphqlArgs(url: pr.url).last == "url=https://github.com/o/luna-notch/pull/29")
    }

    @Test func theTabSaysItsChecksAndReview() {
        #expect(PullRequestTab.checksLine(pr) == "1 check failed · 2 of 5 passed")
        #expect(PullRequestTab.reviewLine(pr) == "Changes requested · 2 unresolved")
    }

    /// The tab is there only while the pull request is open, draft or not.
    @Test func thePullTabShowsOnlyForAnOpenPullRequest() {
        #expect(InspectorTab.shown(pullRequest: nil) == [.changes, .docs, .shell, .session])
        #expect(InspectorTab.shown(pullRequest: pr) == [.changes, .docs, .pull, .shell, .session])
        #expect(InspectorTab.pull.label(changes: 0, commands: 0, pullRequest: 29) == "PR #29")
    }

    @Test func theCardsSplitTheirTitleFromTheirCount() {
        #expect(PullRequestTab.checksTitle(pr) == "1 check failed")
        #expect(PullRequestTab.checksDetail(pr) == "2 of 5 passed")
        #expect(PullRequestTab.reviewTitle(pr) == "Changes requested")
        #expect(PullRequestTab.blockedReason(pr) == "GitHub: changes requested, a check is red")
        #expect(PullRequestTab.initials("jrocha") == "JR" && PullRequestTab.initials("ana-lima") == "AL" && PullRequestTab.initials("x") == "X")
    }
}
