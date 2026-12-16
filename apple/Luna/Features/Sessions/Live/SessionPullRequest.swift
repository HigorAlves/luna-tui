import Foundation

/// The pull request a session works on, as the inspector's PR tab shows it:
/// its branches, its checks one by one, the review threads still open, and
/// what blocks it. Read with `gh api graphql` when the tab is shown or the
/// user asks again; never polled.
struct SessionPullRequest: Equatable, Sendable {
    struct Check: Equatable, Sendable, Identifiable {
        enum State: Equatable, Sendable { case passed, failed, running, skipped }
        let name: String
        let state: State
        let url: URL?
        var id: String { name }
    }

    struct Thread: Equatable, Sendable, Identifiable {
        let path: String
        let line: Int?
        let author: String
        let body: String
        var id: String { "\(path):\(line ?? 0):\(author):\(body.prefix(24))" }
        /// "HookServer.swift:457".
        var place: String { (path as NSString).lastPathComponent + (line.map { ":\($0)" } ?? "") }
    }

    enum Review: Equatable, Sendable { case approved, changesRequested, required, none }

    let number: Int
    let title: String
    let url: URL
    let isDraft: Bool
    let isOpen: Bool
    let base: String
    let head: String
    let review: Review
    let hasConflicts: Bool
    let checks: [Check]
    /// Review threads not yet resolved.
    let threads: [Thread]

    var failing: [Check] { checks.filter { $0.state == .failed } }
    var passed: Int { checks.filter { $0.state == .passed }.count }

    /// What stops a merge now, in GitHub's order of urgency.
    var blockers: [String] {
        var out: [String] = []
        if isDraft { out.append("a draft") }
        if review == .changesRequested { out.append("changes requested") }
        if !failing.isEmpty { out.append(failing.count == 1 ? "a check is red" : "\(failing.count) checks are red") }
        if hasConflicts { out.append("conflicts with \(base)") }
        if review == .required { out.append("a review is needed") }
        return out
    }

    /// The tab's dot: grey while a draft, red when blocked, green when it can go.
    enum Tone: Equatable { case draft, blocked, running, ready }
    var tone: Tone {
        if isDraft { return .draft }
        if !blockers.isEmpty { return .blocked }
        if checks.contains(where: { $0.state == .running }) { return .running }
        return .ready
    }

    // MARK: - Reading it

    /// One query for everything the tab shows, by the PR's link.
    static let query = """
    query($url: URI!) { resource(url: $url) { ... on PullRequest {
      number title url isDraft state baseRefName headRefName reviewDecision mergeable
      commits(last: 1) { nodes { commit { statusCheckRollup { contexts(first: 60) { nodes {
        __typename
        ... on CheckRun { name status conclusion detailsUrl }
        ... on StatusContext { context state targetUrl }
      } } } } } }
      reviewThreads(first: 60) { nodes { isResolved path line comments(first: 1) { nodes { author { login } body } } } }
    } } }
    """

    nonisolated static func graphqlArgs(url: URL) -> [String] {
        ["api", "graphql", "-f", "query=\(query)", "-F", "url=\(url.absoluteString)"]
    }

    /// The branch's own pull request, when the session linked none.
    nonisolated static func branchArgs() -> [String] { ["pr", "view", "--json", "url", "--jq", ".url"] }

    /// `gh api graphql`'s answer, or nil when it is not a pull request.
    nonisolated static func parse(_ json: Data) -> SessionPullRequest? {
        guard let root = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let pr = (root["data"] as? [String: Any])?["resource"] as? [String: Any],
              let number = pr["number"] as? Int, let link = (pr["url"] as? String).flatMap(URL.init(string:)) else { return nil }
        let review: Review = switch pr["reviewDecision"] as? String {
        case "APPROVED": .approved
        case "CHANGES_REQUESTED": .changesRequested
        case "REVIEW_REQUIRED": .required
        default: .none
        }
        let commit = ((pr["commits"] as? [String: Any])?["nodes"] as? [[String: Any]])?.last?["commit"] as? [String: Any]
        let rollup = commit?["statusCheckRollup"] as? [String: Any]
        let contexts = (rollup?["contexts"] as? [String: Any])?["nodes"] as? [[String: Any]] ?? []
        let checks = contexts.compactMap(check)
        let threads = ((pr["reviewThreads"] as? [String: Any])?["nodes"] as? [[String: Any]] ?? []).compactMap { t -> Thread? in
            guard t["isResolved"] as? Bool != true else { return nil }
            let first = ((t["comments"] as? [String: Any])?["nodes"] as? [[String: Any]])?.first
            return Thread(path: t["path"] as? String ?? "", line: t["line"] as? Int,
                          author: ((first?["author"] as? [String: Any])?["login"] as? String) ?? "someone",
                          body: (first?["body"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return SessionPullRequest(number: number, title: pr["title"] as? String ?? "", url: link,
                                  isDraft: pr["isDraft"] as? Bool ?? false, isOpen: pr["state"] as? String == "OPEN",
                                  base: pr["baseRefName"] as? String ?? "", head: pr["headRefName"] as? String ?? "",
                                  review: review, hasConflicts: pr["mergeable"] as? String == "CONFLICTING",
                                  checks: checks, threads: threads)
    }

    /// A check as the tab shows it, read by the one parser (`GitHubCheck.parse`).
    private nonisolated static func check(_ node: [String: Any]) -> Check? {
        guard let c = GitHubCheck.parse(node) else { return nil }
        let state: Check.State = switch c.verdict {
        case .failed: .failed
        case .pending: .running
        case .passed: c.skipped ? .skipped : .passed
        }
        return Check(name: c.name, state: state, url: c.url)
    }

    // MARK: - Jobs for the session

    /// What "Fix the check" puts in the composer. It goes when the user sends it.
    nonisolated static func fixChecksJob(_ pr: SessionPullRequest) -> String {
        GitInbox.fixChecksJob(number: pr.number, failed: pr.failing.map(\.name))
    }

    /// What "Answer N threads" puts in the composer: each thread, numbered.
    nonisolated static func answerThreadsJob(_ pr: SessionPullRequest) -> String {
        let items = pr.threads.enumerated().map { i, t in "\(i + 1). \(t.author) on \(t.path)\(t.line.map { ":\($0)" } ?? ""): \(t.body)" }
        return "Review threads on PR #\(pr.number) still open. Address each, changing the code where it asks for a change:\n"
            + items.joined(separator: "\n")
    }

    /// Marks a draft ready, from the user's click once they confirmed.
    nonisolated static func readyArgs(url: URL) -> [String] { ["pr", "ready", url.absoluteString] }
}

extension SessionPullRequest {
    /// The session's linked pull request, else its branch's own, read once.
    /// Nothing here runs in the test host (`ComposerGit.run` refuses).
    static func load(link: URL?, folder: URL) async -> SessionPullRequest? {
        #if !APPSTORE
        // The machine reads GitHub: it is asked, for a repository it serves.
        if await MachinePulls.shared.repo(link: link, folder: folder) != nil { return await MachinePulls.shared.session(link: link, folder: folder) }
        #endif
        var url = link
        if url == nil, let out = try? await ComposerGit.run(branchArgs(), gh: true, in: folder) {
            url = URL(string: out.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard let url, let out = try? await ComposerGit.run(graphqlArgs(url: url), gh: true, in: folder) else { return nil }
        return parse(Data(out.utf8))
    }

    /// Whether the pull request is the session's own (it opened or linked it),
    /// not only its branch's.
    nonisolated static func isOwn(_ pr: SessionPullRequest?, linked: URL?) -> Bool {
        guard let pr, let linked else { return false }
        return ComposerGit.pullRequestNumber(from: linked.absoluteString) == pr.number
    }

    /// The first pull request link in a command's output: what `gh pr create`
    /// prints when it opened one.
    nonisolated static func createdURL(command: String, output: String) -> URL? {
        guard command.contains("gh pr create") else { return nil }
        guard let range = output.range(of: #"https://github\.com/[^/\s]+/[^/\s]+/pull/\d+"#, options: .regularExpression) else { return nil }
        return URL(string: String(output[range]))
    }

    /// Marks the draft ready for review: only from the user's click, once confirmed.
    static func markReady(_ pr: SessionPullRequest, folder: URL) async throws {
        #if !APPSTORE
        if let repo = await MachinePulls.shared.repo(link: pr.url, folder: folder) {
            try await MachinePulls.shared.ready(repo: repo, number: pr.number)
            return
        }
        #endif
        try await ComposerGit.run(readyArgs(url: pr.url), gh: true, in: folder)
    }
}
