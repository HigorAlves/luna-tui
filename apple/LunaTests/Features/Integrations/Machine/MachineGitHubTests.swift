import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The Luna machine's PRs as Luna's snapshot (Labs: GitHub from the Luna machine):
/// every reader keeps reading `GitHubSnapshot`, and Git draws what the machine decided.
struct MachineGitHubTests {
    private static let decoder = JSONDecoder()

    /// One machine PR as the wire carries it, green and ready unless told otherwise.
    static func wire(_ n: Int = 28, repo: String = "acme/web", author: String = "me", mine: Bool = true, asked: Bool = false,
                     split: String = "ready_to_merge", checks: String = "success", localPath: String? = "/Users/me/Developer/web",
                     task: String? = nil, actions: String? = nil, extra: String = "") throws -> MachinePullRequest {
        let json = """
        {"repo":"\(repo)","number":\(n),"title":"PR \(n)","url":"https://github.com/\(repo)/pull/\(n)","author":"\(author)","mine":\(mine),
         "reviewRequested":\(asked),"isDraft":false,"headRef":"feat/\(n)","baseRef":"main","fromFork":false,"reviewDecision":"APPROVED",
         "mergeable":"MERGEABLE","mergeState":"CLEAN","checks":{"state":"\(checks)","passed":1,"total":2,
         "failed":[],"all":[{"name":"build","state":"SUCCESS","url":null},{"name":"lint","state":"\(checks == "failure" ? "FAILURE" : "SUCCESS")","url":"https://ci/1"}]},
         "unresolvedThreads":0,"split":"\(split)","localPath":\(localPath.map { "\"\($0)\"" } ?? "null"),"task":\(task ?? "null"),
         "updatedAt":"2026-11-27T10:00:00Z","createdAt":"2026-11-25T10:00:00Z","reviewRequestedAt":\(asked ? "\"2026-11-26T09:00:00Z\"" : "null"),
         "threadsComplete":false,"actions":\(actions ?? "null"),"headSha":null,"headCommittedAt":null,"nodeId":null,"body":null\(extra)}
        """
        return try decoder.decode(MachinePullRequest.self, from: Data(json.utf8))
    }

    @Test func theInboxBecomesLunasSnapshotWithTheMachinesFacts() throws {
        let theirs = try Self.wire(212, repo: "acme/api", author: "mkato", mine: false, asked: true, split: "review_requested", localPath: nil)
        let snapshot = MachineGitHub.snapshot(PrSnapshot(prs: [try Self.wire(), theirs], polledAt: "2026-11-27T10:01:00Z", error: nil))
        #expect(snapshot.myPullRequests.map(\.id) == ["acme/web#28"])
        #expect(snapshot.reviewRequests.map(\.id) == ["acme/api#212"])
        #expect(snapshot.isMine("me") && !snapshot.isMine("mkato"))
        let pr = try #require(snapshot.myPullRequests.first)
        #expect(pr.checkList.map(\.name) == ["build", "lint"] && pr.checkTotal == 2)
        #expect(!pr.threadsComplete && pr.createdAt == MachineGitHub.date("2026-11-25T10:00:00Z"))
        #expect(pr.machine?.split == .readyToMerge)
        #expect(pr.machine?.checkout == URL(fileURLWithPath: "/Users/me/Developer/web"))
        #expect(snapshot.reviewRequests.first?.reviewRequestedAt == MachineGitHub.date("2026-11-26T09:00:00Z"))
    }

    @Test func yourReviewAndTheNewCommitsRideAlong() throws {
        let read = try #require(MachineGitHub.pullRequest(try Self.wire(
            extra: #","myReview":{"state":"CHANGES_REQUESTED","submittedAt":"2026-12-11T09:00:00Z"},"updatedSinceMyReview":true"#)))
        #expect(read.machine?.myReview == MyReviewFacts(verdict: .changesRequested, at: MachineGitHub.date("2026-12-11T09:00:00Z")))
        #expect(read.machine?.updatedSinceMyReview == true)
        let older = try #require(MachineGitHub.pullRequest(try Self.wire()))
        #expect(older.machine?.myReview == nil && older.machine?.updatedSinceMyReview == false)
    }

    @Test func gitDrawsTheMachinesGroupAndReasonsInsteadOfDecidingThem() throws {
        let actions = """
        [{"action":"ci_fix","allowed":false,"reason":"no checkout","needsClone":true},
         {"action":"address","allowed":false,"reason":"no unresolved threads","needsClone":false},
         {"action":"review","allowed":false,"reason":"review is for other people's PRs","needsClone":false},
         {"action":"merge","allowed":true,"reason":null,"needsClone":false},
         {"action":"close","allowed":true,"reason":null,"needsClone":false}]
        """
        // Luna's own rule would call this red PR CI failed; the machine says ready, and the machine decides.
        let pr = try #require(MachineGitHub.pullRequest(try Self.wire(split: "ready_to_merge", checks: "failure", localPath: nil, actions: actions)))
        let snapshot = GitHubSnapshot(login: "me", myPullRequests: [pr], myPullRequestCount: 1, reviewRequests: [], reviewRequestCount: 0)
        let pull = try #require(GitInbox.pulls(snapshot).first)
        #expect(pull.split == .readyToMerge)
        #expect(GitInbox.blocker(pull, .merge) == nil)
        #expect(GitInbox.blocker(pull, .answerThreads) == "no unresolved threads")
        #expect(GitInbox.blocker(pull, .fixCI) == "no checkout")
        #expect(GitInbox.needsClone(pull, .fixCI))
        #expect(GitInbox.line(pull, .fixCI) == "No checkout on the Harness: it clones it first")
        #expect(GitInbox.blocker(pull, .openOnGitHub) == nil)
    }

    @Test func aGroupThisLunaDoesntKnowFallsBackOnLunasOwnRule() throws {
        let pr = try #require(MachineGitHub.pullRequest(try Self.wire(split: "some_new_split", checks: "failure")))
        #expect(pr.machine?.split == nil)
        let snapshot = GitHubSnapshot(login: "me", myPullRequests: [pr], myPullRequestCount: 1, reviewRequests: [], reviewRequestCount: 0)
        #expect(GitInbox.pulls(snapshot).first?.split == .ciFailed)
    }

    @Test func theMachinesTaskOnAPRRidesAlongAndWatchingIsKnown() throws {
        let pr = try #require(MachineGitHub.pullRequest(try Self.wire(task: #"{"id":"t1","state":"pr_watch","route":"ci_fix"}"#)))
        #expect(pr.machine?.job == MachinePullFacts.Job(id: "t1", state: "pr_watch", action: .fixCI))
        #expect(pr.machine?.job?.isWatching == true)
        #expect(MachineGitHub.route(.answerThreads) == .address && MachineGitHub.route(.merge) == nil)
    }

    @Test func theMachinesActivityBecomesTheBuddysEventsOnThePRsItNames() throws {
        let snapshot = MachineGitHub.snapshot(PrSnapshot(prs: [try Self.wire()], polledAt: "x", error: nil))
        let events = MachineGitHub.events([
            PrActivity(kind: .readyToMerge, repo: "acme/web", number: 28, title: "PR 28", url: "u", at: "x"),
            PrActivity(kind: .checksFailed, repo: "acme/web", number: 99, title: "gone", url: "u", at: "x"),
        ], in: snapshot)
        #expect(events.map(\.message) == ["web#28 is ready to merge"])
    }
}

@MainActor
struct MachineConnectionTests {
    @Test func waitsLongerAfterEachFailedTryUpToAMinute() {
        #expect((0...8).map { MachineConnection.backoff(attempt: $0) } == [1, 2, 4, 8, 16, 32, 60, 60, 60])
    }

    @Test func neverRunsInTheTestHost() {
        let connection = MachineConnection(isTestHost: true)
        connection.start()
        connection.configurationChanged()
        #expect(connection.github.status == .off)
    }

    @Test func keepsThePRTasksByTheirPRAndLeavesOtherTasksOut() throws {
        let connection = MachineConnection(isTestHost: true, host: FakeHost().host)
        let review = try JSONDecoder().decode(MachineTask.self, from: Data(#"{"id":"r1","title":"Review","state":"awaiting_ship","route":"review","waitingOnYou":true,"updatedAt":"x","source":{"kind":"github_pr","repo":"acme/api","number":212}}"#.utf8))
        let feature = try JSONDecoder().decode(MachineTask.self, from: Data(#"{"id":"f1","title":"Build","state":"implementing","route":"feature","waitingOnYou":false,"updatedAt":"x"}"#.utf8))
        connection.heard(.taskUpdated(review))
        connection.heard(.taskUpdated(feature))
        #expect(connection.github.tasks.keys.sorted() == ["r1"])
    }
}

/// Git's write paths on the machine: the merge sheet's words, and when a clone the machine runs has landed.
struct MachineWritesTests {
    @Test func theMergeSheetSaysTheMachinesWay() {
        let policy = GitMergePolicy.machine(fromFork: false)
        #expect(policy.methodLine == "The repo's, as the Harness picks it")
        #expect(policy.branchLine == "Deleted after")
        #expect(GitMergePolicy.machine(fromFork: true).branchLine == "Kept (it lives in a fork)")
    }

    @Test func aCloneHasLandedWhenThePRShowsItsCheckoutAndFailedInTheMachinesWords() throws {
        let cloning = """
        {"prs":[],"polledAt":"x","error":null,"clones":[{"repo":"acme/orc","dest":"/r/orc","state":"cloning","startedAt":"x","finishedAt":null,"error":null}]}
        """
        let failed = cloning.replacingOccurrences(of: #""state":"cloning""#, with: #""state":"failed""#)
            .replacingOccurrences(of: #""error":null}]"#, with: #""error":"fatal: repository not found"}]"#)
        let decode = { (s: String) in try JSONDecoder().decode(PrSnapshot.self, from: Data(s.utf8)) }
        #expect(MachineGitHub.clone(of: "acme/orc", number: 14, in: [try decode(cloning)]) == .cloning)
        #expect(MachineGitHub.clone(of: "acme/orc", number: 14, in: [try decode(failed)]) == .failed("fatal: repository not found"))
        let landed = PrSnapshot(prs: [try MachineGitHubTests.wire(14, repo: "acme/orc", localPath: "/r/orc")], polledAt: "x", error: nil)
        #expect(MachineGitHub.clone(of: "acme/orc", number: 14, in: [try decode(cloning), landed]) == .landed)
    }
}

/// What review found: the machine's words are never matched, a refusal without words is still one, and off forgets.
struct MachineReviewFixesTests {
    private static func pull(actions: String) throws -> GitPull {
        let pr = try #require(MachineGitHub.pullRequest(try MachineGitHubTests.wire(localPath: nil, actions: actions)))
        let snapshot = GitHubSnapshot(login: "me", myPullRequests: [pr], myPullRequestCount: 1, reviewRequests: [], reviewRequestCount: 0)
        return try #require(GitInbox.pulls(snapshot).first)
    }

    @Test func aCloneIsOfferedWhenTheMachineSaysSoWhateverItsWords() throws {
        let p = try Self.pull(actions: #"[{"action":"ci_fix","allowed":false,"reason":"needs a clone first","needsClone":true}]"#)
        #expect(GitInbox.needsClone(p, .fixCI))
        #expect(GitInbox.blocker(p, .fixCI, directBuild: true) == nil)
    }

    @Test func anActionRefusedWithoutWordsIsStillRefused() throws {
        let p = try Self.pull(actions: #"[{"action":"merge","allowed":false,"reason":null,"needsClone":false}]"#)
        #expect(GitInbox.blocker(p, .merge) == "the Harness says it can't run now")
    }

    @MainActor @Test func turningTheMachineOffForgetsWhatItRead() throws {
        let connection = MachineConnection(isTestHost: true)
        let state = IslandState.shared
        let before = state.githubSnapshot
        defer { state.githubSnapshot = before }
        state.githubSnapshot = MachineGitHub.snapshot(PrSnapshot(prs: [try MachineGitHubTests.wire()], polledAt: "x", error: nil))
        connection.github.forget()
        #expect(state.githubSnapshot == nil)
    }

    @Test func postingAVerdictAsksFirstAndSaysWhatGitHubRecords() throws {
        let review = ReviewDraft(event: .approve, body: "ok", comments: [])
        let p = try Self.pull(actions: "[]")
        #expect(GitMachineCard.confirmTitle(review, pull: p) == "Post approve on web #28?")
        #expect(GitMachineCard.confirmMessage(review).hasPrefix("GitHub records an approval, which can satisfy the repository's rules."))
    }
}
