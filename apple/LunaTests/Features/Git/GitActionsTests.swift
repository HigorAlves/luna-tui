import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// What Git asks of the machine, from the user's click only: how a merge is described before it is sent,
/// and how a pull request is named to an agent.
struct GitActionsTests {
    private typealias T = GitInboxTests

    @Test func theMachineMergesAsTheRepoPicksAndTheBranchGoesUnlessItLivesInAFork() {
        let policy = GitMergePolicy.machine(fromFork: false)
        #expect(policy.deleteBranch && policy.branchLine == "Deleted after" && policy.methodLine == "The repo's, as the Harness picks it")
        let fork = GitMergePolicy.machine(fromFork: true)
        #expect(!fork.deleteBranch && fork.branchLine == "Kept (it lives in a fork)")
    }

    @Test func anAgentIsToldWhichPullRequestAndWhereItGoes() {
        let pull = T.pull(T.pr(28, repo: "HigorAlves/luna-notch"))
        #expect(GitAgentJob.header(pull) == "Pull request https://github.com/HigorAlves/luna-notch/pull/28 (luna-notch #28, feat/x → main).")
    }
}
