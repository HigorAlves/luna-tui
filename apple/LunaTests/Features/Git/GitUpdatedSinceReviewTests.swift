import Testing
import Foundation
@testable import Luna

/// The group for a PR you reviewed that got new commits since: GitHub does not ask for your review again.
struct GitUpdatedSinceReviewTests {
    static let now = GitInboxTests.now

    /// A teammate's PR, read from the machine's all-list.
    private static func read(_ n: Int, updated: Bool, review: MyReviewFacts.Verdict? = .commented, mine: Bool = false) -> GitHubPullRequest {
        var p = GitInboxTests.pr(n, author: mine ? "me" : "kim")
        p.machine = MachinePullFacts(split: .mine, account: .unsaid, mine: mine,
                                     myReview: review.map { MyReviewFacts(verdict: $0, at: now.addingTimeInterval(-3 * 86400)) },
                                     updatedSinceMyReview: updated)
        return p
    }

    private static func snapshot(_ prs: [GitHubPullRequest], asked: [GitHubPullRequest] = []) -> GitHubSnapshot {
        GitHubSnapshot(login: "me", myPullRequests: prs, myPullRequestCount: prs.count, reviewRequests: asked, reviewRequestCount: asked.count)
    }

    @Test func theGroupSitsRightAfterReviewRequested() {
        #expect(GitSplit.sectionOrder.prefix(2) == [.reviewRequested, .updatedSinceReview])
        #expect(GitSplit.updatedSinceReview.label == "Updated since your review")
        #expect(GitSplit.updatedSinceReview.needsMe)
    }

    @Test func anUpdatedPRFromTheAllListJoinsTheInboxOnce() {
        let inbox = Self.snapshot([GitInboxTests.pr(1)])
        let all = Self.snapshot([Self.read(1, updated: true), Self.read(2, updated: true), Self.read(3, updated: false)])
        let pulls = GitInbox.pulls(inbox, updatedSince: all)
        #expect(pulls.map(\.pr.number) == [1, 2])
        #expect(pulls.map(\.split) == [.readyToMerge, .updatedSinceReview])
    }

    @Test func aRequestedPRStaysInReviewRequestedOnly() {
        var asked = Self.read(2, updated: true)
        asked.machine?.split = .reviewRequested
        let pulls = GitInbox.pulls(Self.snapshot([], asked: [asked]), updatedSince: Self.snapshot([Self.read(2, updated: true)]))
        #expect(pulls.map(\.split) == [.reviewRequested])
    }

    @Test func withoutTheAllListNothingChanges() {
        let inbox = Self.snapshot([GitInboxTests.pr(1)])
        #expect(GitInbox.pulls(inbox, updatedSince: nil) == GitInbox.pulls(inbox))
    }

    @Test func theAllRepositoriesViewKeepsItsOwnGroups() {
        let pulls = GitInbox.pulls(Self.snapshot([Self.read(2, updated: true)]))
        #expect(pulls.map(\.split) == [.mine])
    }

    @Test func theNoteSaysWhatYouDidAndWhen() {
        let at = Self.now.addingTimeInterval(-3 * 86400)
        func note(_ v: MyReviewFacts.Verdict) -> String { GitInbox.reviewNote(MyReviewFacts(verdict: v, at: at), now: Self.now) }
        #expect(note(.commented) == "You commented, 3 d ago · new commits since")
        #expect(note(.changesRequested) == "You requested changes, 3 d ago · new commits since")
        #expect(note(.approved) == "You approved, 3 d ago · new commits since")
        #expect(note(.dismissed) == "You reviewed, 3 d ago · new commits since")
        #expect(GitInbox.reviewNote(MyReviewFacts(verdict: .commented, at: nil), now: Self.now) == "You commented · new commits since")
    }

    @Test func theRowUsesTheNoteAndOtherGroupsKeepTheirReason() {
        var updated = GitInbox.pulls(Self.snapshot([], asked: []), updatedSince: Self.snapshot([Self.read(2, updated: true)]))[0]
        #expect(GitInbox.reason(updated, now: Self.now).text == "You commented, 3 d ago · new commits since")
        updated = GitInbox.pulls(Self.snapshot([GitInboxTests.pr(1)]))[0]
        #expect(GitInbox.reason(updated, now: Self.now).text == GitInbox.reason(updated).text)
    }
}
