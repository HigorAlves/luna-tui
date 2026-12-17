import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// Git's pieces while the Luna machine reads GitHub: the row's task tag, the
/// sidebar's foot, the review card's words, All repos and the offline card.
struct GitMachineViewsTests {
    private func job(_ state: String, _ action: GitAction = .fixCI) -> MachinePullFacts.Job { .init(id: "t", state: state, action: action) }

    @Test func aRowSaysWhatTheMachinesTaskDoesWatchesOrWaitsFor() {
        #expect(GitPullRow.jobTag(job("ci_watch")) == "Fixing CI")
        #expect(GitPullRow.jobTag(job("pr_watch")) == "Watching")
        #expect(GitPullRow.jobTag(job("awaiting_ship", .review)) == "Review ready")
        #expect(GitPullRow.jobTag(job("escalated", .answerThreads)) == "Waits for you")
    }

    @Test func theSidebarsFootSaysWhereTheListComesFrom() {
        #expect(GitMachineFoot.words(problem: nil, line: "Read 40 s ago") == "Harness · read 40 s ago")
        #expect(GitMachineFoot.words(problem: nil, line: GitInbox.readLine(Date(timeIntervalSince1970: 0), now: Date(timeIntervalSince1970: 120))) == "Harness · read 2 m ago")
        #expect(GitMachineFoot.words(problem: "down", line: "Read 2 h ago") == "Harness · not reachable")
        #expect(GitMachineFoot.words(problem: nil, line: nil) == "Harness · connecting")
    }

    @Test func theReviewCardNamesTheVerdictItWouldPost() {
        let review = ReviewDraft(event: .requestChanges, body: "b", comments: [.init(path: "a", line: 1, body: "x"), .init(path: "b", line: 2, body: "y")])
        #expect(GitMachineCard.verdict(review.event) == "Request changes")
        #expect(GitMachineCard.commentsLine(review) == "2 line comments")
        #expect(GitMachineCard.title(job("awaiting_ship", .review), review: review, waiting: true) == "Review ready for you")
        #expect(GitMachineCard.title(job("reviewing", .review), review: nil, waiting: false) == "Reviewing on the Harness")
        #expect(GitMachineCard.title(job("pr_watch"), review: nil, waiting: false) == "The Harness watches it")
    }

    @Test func allReposListsNewestFirstInTheSameGroups() {
        let old = GitInboxTests.pull(GitInboxTests.pr(1, hoursAgo: 30))
        let new = GitInboxTests.pull(GitInboxTests.pr(2, hoursAgo: 1))
        let sections = GitInbox.sections([old, new], in: .allRepos)
        #expect(sections.flatMap { $0.pulls.map(\.pr.number) } == [2, 1])
        #expect(sections.allSatisfy { !$0.folded })
        #expect(GitInbox.title(.allRepos) == "All repos")
        #expect(GitInbox.subtitle(count: 38, view: .allRepos) == "38 pull requests · newest first")
        #expect(GitInbox.subtitle(count: 1) == "1 pull request · oldest first")
    }

    @Test func theOfflineCardSaysTheMachineIsDownInItsWords() {
        let down = GitOffline.machineDown("The Luna machine isn't running at 127.0.0.1:4318.")
        #expect(down.reason == "The Luna machine isn't running at 127.0.0.1:4318.")
        #expect(down.command == "pnpm start")
        #expect(down.advice == "Start it with make up; Luna connects again by itself.")
    }

    @Test func allReposKeepsEveryPRYoursOrNot() throws {
        let theirs = try MachineGitHubTests.wire(5, repo: "org/b", author: "someone", mine: false, split: "mine")
        let snapshot = MachineGitHub.allSnapshot(PrSnapshot(prs: [try MachineGitHubTests.wire(), theirs], polledAt: "x", error: nil))
        #expect(GitInbox.pulls(snapshot).map(\.id) == ["acme/web#28", "org/b#5"])
        #expect(GitInbox.pulls(snapshot).map(\.mine) == [true, false])
    }
}
