import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Git's rules while the Luna machine reads GitHub: agents at work, All repos, clones, F and Refresh.
@MainActor
@Suite(.serialized, .tags(.serial))
struct GitMachineRulesTests {
    private typealias T = GitInboxTests

    private func machinePR(_ n: Int, job: String? = nil, blockers: [GitAction: String] = [:], needsClone: Set<GitAction> = []) -> GitHubPullRequest {
        var pr = T.pr(n, repo: "o/a")
        var facts = MachinePullFacts(split: .mine, blockers: blockers, needsClone: needsClone)
        if let job { facts.job = .init(id: "t\(n)", state: job, action: .review) }
        pr.machine = facts
        return pr
    }

    private func snapshot(_ prs: [GitHubPullRequest]) -> GitHubSnapshot {
        GitHubSnapshot(login: "me", myPullRequests: prs, myPullRequestCount: prs.count, reviewRequests: [], reviewRequestCount: 0)
    }

    @Test func onlyARunningTaskOfTheMachinesCountsAsAnAgentAtWork() {
        let running = ["setup", "triage", "test_design", "implementing", "verifying", "e2e", "delivering", "ci_watch",
                       "evidence", "shipping", "reviewing", "addressing"]
        // Waiting on you (a gate, escalated or stopped, paused, not started), or only watching, or ended.
        let not = ["awaiting_ship", "awaiting_setup", "awaiting_answers", "reviewing_memory", "escalated", "paused_rate_limit",
                   "draft", "pr_watch", "closed", "archived", "some_new_state"]
        let prs = (running + not).enumerated().map { machinePR($0.offset + 1, job: $0.element) }
        #expect(InboxDeck.machineAtWork(prs) == Set(prs.prefix(running.count).map(\.id)))
        #expect(InboxDeck.machineAtWork([machinePR(99)]).isEmpty)
    }

    @Test func aPRWhoseTaskWaitsOnYouStaysInTheNotchsInboxWithNoSecondAgent() {
        let waiting = machinePR(1, job: "awaiting_ship", blockers: [.review: "a task is already running for it"])
        let working = machinePR(2, job: "reviewing")
        var sources = InboxQueue.Sources(now: Date())
        sources.reviews = [waiting, working]
        sources.agentAtWork = InboxDeck.machineAtWork(sources.reviews)
        let entries = InboxQueue.entries(sources)
        #expect(entries.map(\.id) == ["review-\(waiting.id)"])
        #expect(entries.first?.agentReady == false)
        // The machine's refusal is what keeps a second agent from being offered.
        #expect(GitInbox.blocker(T.pull(waiting, asked: true), .review) != nil)
    }

    @Test func aRowsTagSaysWhatTheMachinesTaskDoesWatchesOrWaitsFor() {
        let rows: [(state: String, action: GitAction, tag: String)] = [
            ("awaiting_ship", .review, "Review ready"),
            ("escalated", .review, "Waits for you"), ("paused_rate_limit", .review, "Waits for you"),
            ("reviewing", .review, "Reviewing"),
            ("ci_watch", .fixCI, "Fixing CI"), ("pr_watch", .fixCI, "Watching"),
            ("escalated", .answerThreads, "Waits for you"),
        ]
        for row in rows {
            #expect(GitPullRow.jobTag(.init(id: "t", state: row.state, action: row.action)) == row.tag, "\(row.state) \(row.action)")
        }
    }

    @Test func allReposFindsItsRowsHidesWhatWasMergedAndFallsBackWhenItsListIsGone() async {
        let state = IslandState.shared
        let saved = (state.githubSnapshot, state.githubAllSnapshot)
        defer { state.githubSnapshot = saved.0; state.githubAllSnapshot = saved.1 }
        state.githubSnapshot = snapshot([machinePR(1)])
        state.githubAllSnapshot = snapshot([machinePR(1), machinePR(2)])
        let git = GitStore()
        _ = git.pulls
        git.view = .allRepos
        let other = "o/a#2"
        // A row only All repos lists opens its menu too.
        #expect(git.pull(other)?.pr.number == 2)
        #expect(git.shownPulls.map(\.pr.number) == [1, 2] && git.allCount == 2)
        #expect(git.order.contains(other))
        // Merged or closed from here: off All repos as well, and not brought back by the next read.
        git.gone(other)
        #expect(!git.order.contains(other) && git.allCount == 1)
        state.githubSnapshot = snapshot([machinePR(1)])
        state.githubUpdatedAt = Date()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!git.order.contains(other))
        state.githubAllSnapshot = nil
        await eventually("needs you") { git.view == .needsYou }
    }

    @Test func aRowSaysCloningWhileTheMachineClonesItsRepository() throws {
        let clones = [CloneStatus.decoded(repo: "Acme/Web", dest: "/r/web", state: "cloning", startedAt: "s1")]
        let wire = try MachineGitHubTests.wire()
        let inbox = MachineGitHub.snapshot(PrSnapshot(prs: [wire], polledAt: "x", error: nil, clones: clones))
        let all = MachineGitHub.allSnapshot(PrSnapshot(prs: [wire], polledAt: "x", error: nil, clones: clones))
        #expect(inbox.myPullRequests.first?.machine?.cloning == true && all.myPullRequests.first?.machine?.cloning == true)
        let done = MachineGitHub.snapshot(PrSnapshot(prs: [wire], polledAt: "x", error: nil))
        #expect(done.myPullRequests.first?.machine?.cloning == false)
        let pull = try #require(GitInbox.pulls(inbox).first)
        #expect(GitPullRow.accessibilityLabel(pull, now: Date()).contains("Cloning"))
    }

    private func list(_ clones: [CloneStatus]) -> PrSnapshot { PrSnapshot(prs: [], polledAt: "x", error: nil, clones: clones) }

    @Test func aRetriedCloneIgnoresTheFailureThatWasThereBefore() {
        let old = list([.decoded(repo: "o/a", dest: "/r/a", state: "failed", startedAt: "s1", error: "old")])
        #expect(MachineGitHub.clone(of: "o/a", number: 1, in: [old], ignoring: ["s1"]) == .cloning)
        let new = list([.decoded(repo: "o/a", dest: "/r/a", state: "failed", startedAt: "s2", error: "new")])
        #expect(MachineGitHub.clone(of: "o/a", number: 1, in: [new], ignoring: ["s1"]) == .failed("new"))
        #expect(MachineGitHub.cloneRuns(of: "O/A", in: [old]) == ["s1"])
    }

    @Test func theCloneWaitEndsWhenItsTaskIsCancelled() async {
        let waiting = Task { @MainActor in
            try await GitActions.awaitClone(of: "o/a", number: 1, ignoring: [], lists: { [] })
        }
        try? await Task.sleep(for: .milliseconds(30))
        waiting.cancel()
        await #expect(throws: CancellationError.self) { _ = try await waiting.value }
    }

    @Test func aCloneTheMachineEndedHasLandedWhetherOrNotAListShowsItYet() {
        let done = list([.decoded(repo: "O/A", dest: "/r/a", state: "done", startedAt: "s2")])
        #expect(MachineGitHub.clone(of: "o/a", number: 1, in: [done], ignoring: ["s1"]) == .landed)
        #expect(MachineGitHub.clone(of: "o/a", number: 1, in: [done], ignoring: ["s2"]) == .cloning, "one that was there before")
        #expect(MachineGitHub.wireRepo("o/a") == "github.com/o/a")
        #expect(GitCloneSheet.machineLine("orc") == "The Harness clones it beside its other repositories, as orc.")
    }
}

private extension CloneStatus {
    static func decoded(repo: String, dest: String, state: String, startedAt: String, error: String? = nil) -> CloneStatus {
        let json = #"{"repo":"\#(repo)","dest":"\#(dest)","state":"\#(state)","startedAt":"\#(startedAt)","finishedAt":null,"error":\#(error.map { "\"\($0)\"" } ?? "null")}"#
        return try! JSONDecoder().decode(CloneStatus.self, from: Data(json.utf8))
    }
}
