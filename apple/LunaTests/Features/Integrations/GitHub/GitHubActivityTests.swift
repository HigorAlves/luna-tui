import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
import LunaRuntime

/// What the buddy shows of a pull request: its checks, its review and merge state as GitHub words them.
struct GitHubSnapshotTests {

    private func pr(_ number: Int, review: GitHubPullRequest.Review = .none, mergeable: GitHubPullRequest.Mergeable = .mergeable,
                    draft: Bool = false) -> GitHubPullRequest {
        var p = GitHubPullRequest(repository: "a/b", number: number, title: "PR \(number)", url: URL(string: "https://github.com/a/b/pull/\(number)")!,
                                  author: "someone", branch: "feat/x", isDraft: draft, updatedAt: .distantPast, checks: .passing, review: review,
                                  hasConflicts: mergeable == .conflicting)
        p.mergeable = mergeable
        return p
    }

    @Test func checkStatesAreMapped() {
        #expect(GitHubPullRequest.Checks(rollup: "SUCCESS") == .passing)
        #expect(GitHubPullRequest.Checks(rollup: "FAILURE") == .failing)
        #expect(GitHubPullRequest.Checks(rollup: "ERROR") == .failing)
        #expect(GitHubPullRequest.Checks(rollup: "PENDING") == .running)
        #expect(GitHubPullRequest.Checks(rollup: "EXPECTED") == .running)
        #expect(GitHubPullRequest.Checks(rollup: nil) == .none)
    }

    @Test func reviewAndMergeStatesDecideReadyToMerge() {
        #expect(pr(1, review: .approved).isReadyToMerge)
        #expect(!pr(2, review: .changesRequested, mergeable: .conflicting).isReadyToMerge)
        #expect(!pr(3, review: .approved, draft: true).isReadyToMerge, "a draft is never ready")
    }
}

/// What changed between two polls — what the buddy tells you about.
struct GitHubEventTests {

    /// In a repository that asks for a review; GitHub has worked out whether it merges.
    private func pr(_ n: Int, checks: GitHubPullRequest.Checks = .passing, review: GitHubPullRequest.Review = .required,
                    mergeable: Bool = true, draft: Bool = false) -> GitHubPullRequest {
        var p = GitHubPullRequest(repository: "a/b", number: n, title: "PR \(n)", url: URL(string: "https://github.com/a/b/pull/\(n)")!,
                                  author: "x", branch: "b\(n)", isDraft: draft, updatedAt: .distantPast,
                                  checks: checks, review: review, hasConflicts: !mergeable)
        p.mergeable = mergeable ? .mergeable : .conflicting
        return p
    }

    private func snapshot(mine: [GitHubPullRequest] = [], reviews: [GitHubPullRequest] = []) -> GitHubSnapshot {
        GitHubSnapshot(login: "me", myPullRequests: mine, myPullRequestCount: mine.count,
                       reviewRequests: reviews, reviewRequestCount: reviews.count)
    }

    /// The first poll after launch has nothing to compare with; it is told as
    /// a digest instead of one alert per open PR.
    @Test func theFirstPollRaisesNoEvents() {
        #expect(GitHubActivity.events(from: nil, to: snapshot(reviews: [pr(1)])).isEmpty)
    }

    @Test func aNewReviewRequestIsAnnounced() {
        let events = GitHubActivity.events(from: snapshot(reviews: [pr(1)]), to: snapshot(reviews: [pr(1), pr(2)]))
        #expect(events == [.reviewRequested(pr(2))])
    }

    @Test func checksTurningRedOrGreenAreAnnounced() {
        let failed = GitHubActivity.events(from: snapshot(mine: [pr(1, checks: .running)]),
                                           to: snapshot(mine: [pr(1, checks: .failing)]))
        #expect(failed == [.checksFailed(pr(1, checks: .failing))])
        let fixed = GitHubActivity.events(from: snapshot(mine: [pr(1, checks: .failing)]),
                                          to: snapshot(mine: [pr(1, checks: .passing)]))
        #expect(fixed == [.checksPassed(pr(1, checks: .passing))])
    }

    /// Running → passing is the normal case, not news; failing → passing is.
    @Test func passingAfterRunningIsNotNews() {
        #expect(GitHubActivity.events(from: snapshot(mine: [pr(1, checks: .running)]),
                                      to: snapshot(mine: [pr(1, checks: .passing)])).isEmpty)
    }

    @Test func becomingReadyToMergeIsAnnounced() {
        let events = GitHubActivity.events(from: snapshot(mine: [pr(1, review: .required)]),
                                           to: snapshot(mine: [pr(1, review: .approved)]))
        #expect(events == [.readyToMerge(pr(1, review: .approved))])
    }

    @Test func changesRequestedIsAnnounced() {
        let events = GitHubActivity.events(from: snapshot(mine: [pr(1, review: .required)]),
                                           to: snapshot(mine: [pr(1, review: .changesRequested)]))
        #expect(events == [.changesRequested(pr(1, review: .changesRequested))])
    }

    // MARK: - Digest

    @Test func theDigestSaysWhatNeedsYou() {
        let s = snapshot(mine: [pr(1, checks: .failing), pr(2, review: .approved), pr(3, checks: .running)],
                         reviews: [pr(4), pr(5), pr(6)])
        #expect(GitHubActivity.digest(s) == "3 PRs are waiting for your review · 1 of your PRs has failing checks · 1 is ready to merge")
    }

    @Test func theDigestSpeaksInTheSingular() {
        #expect(GitHubActivity.digest(snapshot(reviews: [pr(1)])) == "1 PR is waiting for your review")
    }

    @Test func nothingToDoMeansNoDigest() {
        #expect(GitHubActivity.digest(snapshot(mine: [pr(1, checks: .running)])) == nil)
    }

    /// The buddy speaks up on a schedule, but never twice inside the interval and
    /// never during a focus session.
    @Test func theDigestKeepsItsDistance() {
        let now = Date()
        #expect(GitHubActivity.isDigestDue(now: now, lastSaid: nil, every: 7200, focusing: false))
        #expect(!GitHubActivity.isDigestDue(now: now, lastSaid: now.addingTimeInterval(-600), every: 7200, focusing: false))
        #expect(GitHubActivity.isDigestDue(now: now, lastSaid: now.addingTimeInterval(-7300), every: 7200, focusing: false))
        #expect(!GitHubActivity.isDigestDue(now: now, lastSaid: nil, every: 7200, focusing: true))
        #expect(!GitHubActivity.isDigestDue(now: now, lastSaid: nil, every: 0, focusing: false), "0 turns it off")
    }

    // MARK: - Claude Code sessions

    @Test func aRemoteURLNamesItsRepository() {
        #expect(GitHubActivity.repository(fromRemote: "https://github.com/HigorAlves/luna.git") == "HigorAlves/luna")
        #expect(GitHubActivity.repository(fromRemote: "https://github.com/HigorAlves/luna") == "HigorAlves/luna")
        #expect(GitHubActivity.repository(fromRemote: "git@github.com:HigorAlves/luna.git") == "HigorAlves/luna")
        #expect(GitHubActivity.repository(fromRemote: "ssh://git@github.com/HigorAlves/luna.git") == "HigorAlves/luna")
        #expect(GitHubActivity.repository(fromRemote: "https://gitlab.com/a/b.git") == nil)
    }

    @Test func aSessionFindsThePullRequestForItsBranch() {
        let s = snapshot(mine: [pr(1), pr(2)])
        #expect(GitHubActivity.pullRequest(in: s, repository: "a/b", branch: "b2")?.number == 2)
        #expect(GitHubActivity.pullRequest(in: s, repository: "a/b", branch: "main") == nil)
        #expect(GitHubActivity.pullRequest(in: s, repository: "c/d", branch: "b2") == nil)
    }

    @Test func theFixPromptNamesThePullRequest() {
        let prompt = GitHubActivity.fixChecksPrompt(for: pr(10, checks: .failing))
        #expect(prompt.contains("#10"))
        #expect(prompt.contains("gh pr checks 10"))
    }
}

/// The login shell's tagged lines survive a banner.
struct LoginShellTests {
    @Test func taggedLinesSurviveABanner() {
        let out = "Welcome!\n\nLUNA_PATH=/opt/homebrew/bin:/usr/bin\nLUNA_GH=/opt/homebrew/bin/gh\n"
        #expect(LoginShell.tagged(out) == ["LUNA_PATH": "/opt/homebrew/bin:/usr/bin", "LUNA_GH": "/opt/homebrew/bin/gh"])
    }
}

/// Once the machine works out the inbox its pull requests are said from its notices: GitHub's own line stays silent, and Home's digest still hears it.
@MainActor
struct GitHubActivityGuardTests {
    @Test func theMachinesPullRequestsAreSaidOnce() {
        #expect(!ChatSay.saysOwn(byMachine: true), "the machine's notices say it")
        #expect(!ChatSay.saysOwn(byMachine: true, noNotices: false), "what the machine read is its notices'")
        #expect(ChatSay.saysOwn(byMachine: false, noNotices: false), "what Luna read is Luna's")
        #expect(ChatSay.saysOwn(byMachine: true, noNotices: true), "nobody else says it")
    }
}
