import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// What the GitHub poll reads for Git, and the one rule each surface shares:
/// lists cut short, the counts behind them, ready to merge, since when a pull
/// request has waited, GitHub's words read leniently, and the deleted author.
struct GitDataTests {
    private typealias T = GitInboxTests
    private static let now = GitInboxTests.now

    private static func green(_ n: Int) -> [GitHubCheck] {
        (0..<n).map { GitHubCheck.run(name: "job \($0)", status: "COMPLETED", conclusion: "SUCCESS", url: nil) }
    }

    /// A pull request whose rollup says one thing and whose list another.
    private static func pr(listed: [GitHubCheck], total: Int?, rollup: GitHubPullRequest.Checks,
                           mergeState: GitHubPullRequest.MergeState = "UNKNOWN") -> GitHubPullRequest {
        var p = GitHubPullRequest(repository: "o/a", number: 12, title: "t", url: URL(string: "https://github.com/o/a/pull/12")!,
                                  author: "me", branch: "feat/x", isDraft: false, updatedAt: now, checks: rollup,
                                  review: .approved, hasConflicts: false)
        p.mergeable = .mergeable; p.mergeState = mergeState
        p.checkList = listed; p.checkTotal = total
        return p
    }

    // MARK: Lists cut short

    /// 45 checks, 40 read and green, the 43rd red: the rollup says so.
    @Test func aRedCheckPastTheListStillFailsAndTheTotalIsTrue() {
        let p = Self.pr(listed: Self.green(40), total: 45, rollup: .failing, mergeState: "CLEAN")
        let c = GitChecks.of(p)
        #expect(!p.checksComplete && !c.complete)
        #expect(c.state == .failure && c.passed == 40 && c.total == 45)
        #expect(GitInbox.checksCard(c) == ("Checks failed", "40 of 45"))
        #expect(T.pull(p).split == .ciFailed)
        #expect(!p.isReadyToMerge, "never Ready to merge on a red rollup")
        #expect(GitInbox.reason(T.pull(p)).text == "Checks failed · 40/45")

        let running = Self.pr(listed: Self.green(40), total: 45, rollup: .running)
        #expect(GitChecks.of(running).state == .pending)
        let green = Self.pr(listed: Self.green(40), total: 45, rollup: .passing)
        #expect(GitChecks.of(green).state == .success && GitChecks.of(green).total == 45)
        let whole = Self.pr(listed: Self.green(3), total: 3, rollup: .failing)
        #expect(GitChecks.of(whole).state == .success && GitChecks.of(whole).complete, "a whole list is the authority")
    }

    @Test func aSearchCutAtAPageSaysHowManyWereListed() {
        let big = Self.pr(listed: Self.green(1), total: 45, rollup: .failing)
        #expect(big.checkTotal == 45 && !big.checksComplete)
        var long = Self.pr(listed: [], total: 0, rollup: .passing)
        long.threadsComplete = false
        #expect(long.unresolvedThreads == 0 && long.threadsMayBeOpen, "the threads past the page may be open")
        #expect(GitHubLogin.author(nil) == "ghost", "a deleted account is luna-tui's ghost")
        let s = GitHubSnapshot(login: "me", myPullRequests: [big], myPullRequestCount: 125, reviewRequests: [], reviewRequestCount: 1)
        #expect(s.mineListed == GitListed(listed: 1, total: 125) && s.mineListed.label == "1 of 125")
        #expect(s.reviewsListed.label == "0 of 1")
        #expect(GitInbox.listed(s).mine.label == "1 of 125")
    }

    /// Threads cut short may hide an open one: not ready, filed with the changes.
    @Test func threadsCutShortAreNotReady() {
        var p = T.pr(review: .approved, mergeState: "CLEAN")
        p.threadsComplete = false
        let pull = T.pull(p)
        #expect(pull.split == .changesRequested && !p.isReadyToMerge)
        #expect(GitInbox.reason(pull).text == "Threads not all read")
        #expect(GitInbox.blocker(pull, .answerThreads) == nil, "an agent can read the rest")
        #expect(GitInbox.reviewCard(pull).detail == "0+ unresolved threads")
        p.unresolvedThreads = 3
        #expect(GitInbox.reason(T.pull(p)).text == "3+ unresolved threads")
        #expect(GitListed(listed: 100, total: 100).label == nil)
    }

    // MARK: One rule for ready to merge

    /// The notch, the buddy, the board and the chat say ready exactly when Git files it so.
    @Test func everySurfaceAgreesWithGitsReadyToMerge() {
        let cases: [GitHubPullRequest] = [
            T.pr(1, review: .approved), T.pr(2), T.pr(3, review: .required), T.pr(4, review: .required, mergeState: "CLEAN"),
            T.pr(5, review: .approved, mergeable: "CONFLICTING"), T.pr(6, checks: T.red, review: .approved),
            T.pr(7, checks: T.running, review: .approved), T.pr(8, mergeState: "UNSTABLE"), T.pr(9, checks: T.running, mergeState: "UNSTABLE"),
            T.pr(10, review: .approved, mergeState: "BLOCKED"), T.pr(11, review: .approved, mergeState: "BEHIND"),
            T.pr(12, draft: true, mergeState: "CLEAN"), T.pr(13, mergeState: "CLEAN", threads: 1),
            T.pr(14, review: .changesRequested, mergeState: "CLEAN"), T.pr(15, review: .approved, mergeable: "UNKNOWN"),
            T.pr(16, mergeState: "MERGE_QUEUED"),
        ]
        let snapshot = GitHubSnapshot(login: "me", myPullRequests: cases,
                                      myPullRequestCount: cases.count, reviewRequests: [], reviewRequestCount: 0)
        var ready = 0
        for p in snapshot.myPullRequests {
            let git = T.pull(p).split == .readyToMerge
            ready += git ? 1 : 0
            #expect(p.isReadyToMerge == git, "\(p.mergeState) \(p.review)")
            #expect(snapshot.readyToMerge.contains(p) == git)
            #expect((LunaStatus.PullRequest(p).state == "ready to merge") == git)
        }
        #expect(ready == 4, "approved, no review asked, CLEAN, UNSTABLE green")
        #expect(GitHubActivity.digest(snapshot)?.contains("4 are ready to merge") == true)
    }

    // MARK: Waiting since

    @Test func aReviewWaitsSinceItWasAskedYoursSinceItWasOpened() {
        var asked = T.pr(author: "them", hoursAgo: 1)
        asked.createdAt = Self.now.addingTimeInterval(-10 * 86400)
        asked.reviewRequestedAt = Self.now.addingTimeInterval(-2 * 86400)
        #expect(GitInbox.waitingSince(T.pull(asked, asked: true)) == asked.reviewRequestedAt)
        var mine = T.pr(hoursAgo: 1)
        mine.createdAt = Self.now.addingTimeInterval(-5 * 86400)
        #expect(GitInbox.waitingSince(T.pull(mine)) == mine.createdAt)
        #expect(GitInbox.waitingSince(T.pull(T.pr(hoursAgo: 3))) == Self.now.addingTimeInterval(-3 * 3600), "read without either: its update")
        var notAsked = asked; notAsked.reviewRequestedAt = nil
        #expect(GitInbox.waitingSince(T.pull(notAsked, asked: true)) == asked.createdAt)

        // Oldest first by it, though the newer one was updated longer ago.
        var a = T.pr(1, author: "them", hoursAgo: 50); a.reviewRequestedAt = Self.now.addingTimeInterval(-3600)
        var b = T.pr(2, author: "them", hoursAgo: 1); b.reviewRequestedAt = Self.now.addingTimeInterval(-7200)
        #expect(GitInbox.items([T.pull(a, asked: true), T.pull(b, asked: true)], in: .reviewRequested).map(\.pr.number) == [2, 1])
    }

    // MARK: Up next counts Git's group

    @Test func upNextCountsReviewRequestedAsGitDoes() {
        let theirs = T.pr(1, author: "them"), yours = T.pr(2, author: "me")
        let s = GitHubSnapshot(login: "me", myPullRequests: [yours], myPullRequestCount: 1,
                               reviewRequests: [theirs, yours], reviewRequestCount: 2)
        #expect(GitInbox.reviewRequested(s).map(\.pr.number) == [1])
        #expect(GitInbox.counts(GitInbox.pulls(s))[.reviewRequested] == 1)
        let line = UpNext.lines(UpNext.Inputs(github: s, now: Self.now)).first { $0.kind == .reviews }
        #expect(line?.text == "Review requested · 1", "your own PR, asked of your team, is yours")
        #expect(GitHubActivity.digest(s)?.hasPrefix("1 PR is waiting for your review") == true)
        let only = GitHubSnapshot(login: "me", myPullRequests: [yours], myPullRequestCount: 1,
                                  reviewRequests: [yours], reviewRequestCount: 1)
        #expect(UpNext.lines(UpNext.Inputs(github: only, now: Self.now)).allSatisfy { $0.kind != .reviews })
        #expect(GitHubActivity.events(from: only, to: s) == [.reviewRequested(theirs)])
    }

    // MARK: GitHub's words, leniently

    @Test func mergeStatesDecodeAnyStringAndNeverFail() throws {
        let states = try JSONDecoder().decode([GitHubPullRequest.MergeState].self,
                                              from: Data(#"["CLEAN","has_hooks","MERGE_QUEUED","",null,7]"#.utf8))
        #expect(states == [.clean, .hasHooks, .other("MERGE_QUEUED"), .unknown, .unknown, .unknown])
        let mergeable = try JSONDecoder().decode([GitHubPullRequest.Mergeable].self, from: Data(#"["CONFLICTING","MAYBE",false]"#.utf8))
        #expect(mergeable == [.conflicting, .other("MAYBE"), .unknown])
        let back = try JSONEncoder().encode([GitHubPullRequest.MergeState.other("MERGE_QUEUED"), .behind])
        #expect(String(decoding: back, as: UTF8.self) == #"["MERGE_QUEUED","BEHIND"]"#)
        #expect(GitHubPullRequest.MergeState("UNKNOWN") == .unknown && GitHubPullRequest.Mergeable(nil) == .unknown)
        // A state this Luna doesn't know is not ready, and not GitHub's silence either.
        #expect(!T.pr(mergeState: "MERGE_QUEUED").isReadyToMerge)
    }

    @Test func aDeletedAuthorIsTheGhost() {
        #expect(GitHubLogin.author(nil) == "ghost" && GitHubLogin.author(" ") == "ghost" && GitHubLogin.author("ana") == "ana")
        let p = T.pr(author: "")
        #expect(GitInbox.author(p) == "ghost")
        #expect(GitInbox.matches(T.pull(p), query: "ghost"))
        #expect(GitHubActivity.Event.reviewRequested(p).message.hasPrefix("ghost asked"))
        #expect(GitHubLogin.initials("HigorAlves") == "HA" && PullRequestTab.initials("HigorAlves") == "HA", "one rule for avatars")
    }

    // MARK: One check parser, one fix job

    @Test func everyReaderOfChecksSharesOneParser() {
        #expect(GitHubCheck.parse(["__typename": "CheckRun", "name": "lint", "status": "COMPLETED", "conclusion": "FAILURE"])?.verdict == .failed)
        #expect(GitHubCheck.parse(["__typename": "StatusContext", "context": "cla", "state": "SUCCESS"])?.verdict == .passed)
        #expect(GitHubCheck.parse(["conclusion": "SUCCESS"])?.verdict == .passed, "gh's rollup without a status completed")
        #expect(GitHubCheck.parse(["state": "PENDING"])?.verdict == .pending, "a status without its type")
        #expect(GitHubCheck.parse(["name": "e2e", "status": "QUEUED"])?.verdict == .pending)
        #expect(GitHubCheck.parse(["__typename": "CheckRun", "status": "COMPLETED", "conclusion": "SKIPPED"])?.skipped == true)
        #expect(GitHubCheck.parse(["__typename": "Something"]) == nil)
        #expect(BoardPullRequest.parse(listJSON: Data(#"[{"number":1,"url":"https://g/p/1","state":"OPEN","statusCheckRollup":[{"__typename":"CheckRun","name":"x","status":"COMPLETED","conclusion":"STARTUP_FAILURE"}]}]"#.utf8))?.checks == .failing, "the board knows every failed conclusion Git does")
    }

    @Test func oneFixTheChecksJob() throws {
        let job = GitInbox.fixChecksJob(number: 29, failed: ["lint"])
        #expect(job == "On PR #29, the check lint failed. Read the failing log (`gh pr checks 29`, then `gh run view --log-failed`), find the cause and fix it.")
        #expect(GitInbox.fixChecksJob(number: 3, failed: ["a", "b"]).hasPrefix("On PR #3, the checks a, b failed."))
        let session = try #require(SessionPullRequest.parse(Data(SessionPullRequestTests.json.utf8)))
        #expect(SessionPullRequest.fixChecksJob(session) == GitInbox.fixChecksJob(number: 29, failed: ["build · mod tests (2.1.287)"]))
        let pr = T.pr(29, checks: T.red)
        #expect(GitHubActivity.fixChecksPrompt(for: pr).hasPrefix(GitInbox.fixChecksJob(pr)))
        #expect(GitInbox.fixChecksJob(pr).contains("(https://github.com/o/a/pull/29), the check lint failed"))
    }
}
