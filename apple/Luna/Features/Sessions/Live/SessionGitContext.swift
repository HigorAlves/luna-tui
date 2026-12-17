import Foundation
import Observation
import LunaRuntime

/// Which GitHub repository and branch each Claude Code session is working in,
/// and the user's open pull request for it — so the session view can show its
/// checks and offer "Ask Claude to fix". Asked of `git` in the session's
/// folder; direct build only, as the sandbox cannot run git elsewhere.
@MainActor
@Observable
final class SessionGitContext {
    static let shared = SessionGitContext()

    @ObservationIgnored private let island: IslandState

    init(island: IslandState = .shared) { self.island = island }

    struct Context: Equatable {
        let repository: String
        let branch: String
    }

    private(set) var contexts: [String: Context] = [:]
    private(set) var pullRequests: [String: GitHubPullRequest] = [:]
    @ObservationIgnored private var inFlight: Set<String> = []

    func pullRequest(forSession sessionId: String) -> GitHubPullRequest? { pullRequests[sessionId] }

    /// Looks the session's repository and branch up again. Cheap; called when
    /// a session appears and when a turn ends, since the branch can change.
    func lookup(sessionId: String, cwd: String) {
        #if !APPSTORE
        guard !cwd.isEmpty, !inFlight.contains(sessionId) else { return }
        inFlight.insert(sessionId)
        Task {
            let context = await Self.context(in: cwd)
            inFlight.remove(sessionId)
            guard contexts[sessionId] != context else { return }
            contexts[sessionId] = context
            if let snapshot = island.githubSnapshot { refreshPullRequests(from: snapshot) }
        }
        #endif
    }

    /// Test hook: a session's context without asking git.
    func setContext(_ context: Context, forSession sessionId: String) { contexts[sessionId] = context }

    func forget(_ sessionId: String) {
        contexts.removeValue(forKey: sessionId)
        pullRequests.removeValue(forKey: sessionId)
    }

    func refreshPullRequests(from snapshot: GitHubSnapshot) {
        var found: [String: GitHubPullRequest] = [:]
        for (session, context) in contexts {
            found[session] = GitHubActivity.pullRequest(in: snapshot, repository: context.repository,
                                                        branch: context.branch)
        }
        if found != pullRequests { pullRequests = found }
    }

    private nonisolated static func context(in cwd: String) async -> Context? {
        let git = URL(fileURLWithPath: "/usr/bin/git")
        guard let branch = await LoginShell.run(git, ["-C", cwd, "rev-parse", "--abbrev-ref", "HEAD"],
                                                path: nil, timeout: 5),
              branch.exitCode == 0,
              let remote = await LoginShell.run(git, ["-C", cwd, "remote", "get-url", "origin"],
                                                path: nil, timeout: 5),
              remote.exitCode == 0,
              let repository = GitHubActivity.repository(fromRemote: remote.stdout)
        else { return nil }
        let name = branch.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name == "HEAD" ? nil : Context(repository: repository, branch: name)
    }
}
