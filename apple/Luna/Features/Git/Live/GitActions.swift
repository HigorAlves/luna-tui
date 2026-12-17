import Foundation
#if !APPSTORE
import LunaMachine
#endif
import Observation

/// What the confirmation shows before a merge: the Luna machine merges and picks the repo's method itself
/// (squash, else a merge commit, else rebase), deleting the branch unless it lives in a fork.
struct GitMergePolicy: Equatable, Sendable {
    /// The head is deleted after, unless it lives in a fork (nothing there can delete it).
    let deleteBranch: Bool

    /// The sheet's Method line.
    var methodLine: String { "The repo's, as the Harness picks it" }
    /// The sheet's Branch line.
    var branchLine: String { deleteBranch ? "Deleted after" : "Kept (it lives in a fork)" }

    /// What the machine will do: nothing is read first, the machine decides at the merge.
    nonisolated static func machine(fromFork: Bool) -> GitMergePolicy { GitMergePolicy(deleteBranch: !fromFork) }
}

/// What an agent is asked to do, in words: how a pull request is named to it.
enum GitAgentJob {
    /// "Pull request https://… (luna-notch #28, feat/codex → main)."
    nonisolated static func header(_ p: GitPull) -> String {
        "Pull request \(p.pr.url.absoluteString) (\(p.repoName) #\(p.pr.number), \(p.pr.branch) → \(p.pr.base.isEmpty ? "its base" : p.pr.base))."
    }
}

/// Runs Git's actions from the user's click, on the Luna machine: merge and close after the confirmation, a clone
/// by the repository's name, and an agent's task on a pull request. Luna runs no gh or git of its own here, and
/// no agent or harness can reach it.
@MainActor
@Observable
final class GitActions {
    static let shared = GitActions()

    @ObservationIgnored private let store: GitStore
    #if APPSTORE
    // The App Store build has no Luna machine.
    init(store: GitStore = .shared) {
        self.store = store
    }
    #else
    @ObservationIgnored private let connection: MachineConnection

    init(store: GitStore = .shared, connection: MachineConnection = .shared) {
        self.store = store
        self.connection = connection
    }
    #endif

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Merges, from the confirmation's button only. The row leaves the list at once, whether or not the next poll has caught up.
    func merge(_ pull: GitPull) async throws {
        #if APPSTORE
        throw Failure(message: Self.needsMachine)
        #else
        try await machine(pull.pr) { try await $0.merge(repo: pull.pr.repository, number: pull.pr.number) }
        store.gone(pull.id)
        #endif
    }

    /// Closes without merging, from the confirmation's button only; the branch stays.
    func close(_ pull: GitPull) async throws {
        #if APPSTORE
        throw Failure(message: Self.needsMachine)
        #else
        try await machine(pull.pr) { try await $0.close(repo: pull.pr.repository, number: pull.pr.number) }
        store.gone(pull.id)
        #endif
    }

    /// Starts an agent's task on a pull request, on the machine, in its sandbox: no session here.
    func start(_ action: GitAction, _ pull: GitPull) async throws {
        #if APPSTORE
        throw Failure(message: Self.needsMachine)
        #else
        guard action.isAgent, let route = MachineGitHub.route(action) else { throw Failure(message: "\(action.title) isn't an agent's job.") }
        try await machine(pull.pr) { _ in try await connection.github.startTask(repo: pull.pr.repository, number: pull.pr.number, route: route) }
        #endif
    }

    #if APPSTORE
    private static let needsMachine = "The Harness is in Luna's direct build."
    #else
    /// One call to the machine on a pull request; its refusal reaches the user in its words. With no account
    /// chosen for the repository nothing is sent: the machine would refuse it, and no other account
    /// stands in for it.
    private func machine<T>(_ pr: GitHubPullRequest, _ call: (MachineClient) async throws -> T) async throws -> T {
        if let why = connection.github.writer(pr).refusal { throw Failure(message: why.sentence + ".") }
        do { return try await call(connection.client) }
        catch let error as MachineError { throw Failure(message: error.message) }
    }

    /// The machine clones in the background, under the folder it sees, by the repository's name. Done
    /// once the pull request shows its checkout or the run is; one that failed says why, in its words.
    func cloneOnMachine(_ pr: GitHubPullRequest) async throws {
        let github = connection.github
        let lists = { [github.inbox, github.all].compactMap { $0 } }
        // An earlier try's failure stays listed for a while: not this one's.
        let before = MachineGitHub.cloneRuns(of: pr.repository, in: lists())
        try await machine(pr) { try await $0.clone(repo: MachineGitHub.wireRepo(pr.repository)) }
        try await Self.awaitClone(of: pr.repository, number: pr.number, ignoring: before, lists: lists)
    }

    /// How long a clone of a big repository may take before the wait gives up.
    static let cloneTimeout: TimeInterval = 30 * 60

    /// Waits until the clone lands or fails; ends with its task (the sheet put away).
    static func awaitClone(of repo: String, number: Int, ignoring: Set<String>, lists: () -> [PrSnapshot]) async throws {
        let deadline = Date().addingTimeInterval(cloneTimeout)
        while Date() < deadline {
            try Task.checkCancellation()
            switch MachineGitHub.clone(of: repo, number: number, in: lists(), ignoring: ignoring) {
            case .landed: return
            case .failed(let why): throw Failure(message: why)
            case .cloning: try await Task.sleep(for: .seconds(1))
            }
        }
        throw Failure(message: "The Harness is still cloning \(repo); its checkout shows once it lands.")
    }
    #endif
}
