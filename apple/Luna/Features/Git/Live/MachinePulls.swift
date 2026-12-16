#if !APPSTORE
import Foundation
import LunaMachine

// MARK: - MachinePulls
// What a session's PR tab, the composer and a board ticket ask of GitHub while
// the Luna machine reads it: the machine is asked, not `gh`. Only for a
// repository on github.com, the one host it has; another host's is the CLI's,
// as before. Git stays local: the branch and its push are the folder's own, by
// the user's git sign-in. Each is a click, or read once where it shows.

@MainActor
struct MachinePulls {
    static let shared = MachinePulls()

    var isOn: @MainActor () -> Bool
    var client: @MainActor () -> MachineClient
    /// Who a write on a repository ("owner/name") goes as.
    var writer: @MainActor (String) -> MachineWriter
    var origin: @MainActor (URL) -> GitHubRepoRef?
    var git: @MainActor ([String], URL) async throws -> String
    /// The open pull requests of a repository the machine lists already.
    var listed: @MainActor (String) -> [GitHubRef]

    /// The machine's own, each part replaceable by a test.
    init(machine: MachineConnection = .shared,
         isOn: (@MainActor () -> Bool)? = nil,
         client: (@MainActor () -> MachineClient)? = nil,
         writer: (@MainActor (String) -> MachineWriter)? = nil,
         origin: @escaping @MainActor (URL) -> GitHubRepoRef? = { GitHubRepoRef.origin(of: $0) },
         git: @escaping @MainActor ([String], URL) async throws -> String = { try await ComposerGit.run($0, in: $1) },
         listed: (@MainActor (String) -> [GitHubRef])? = nil) {
        self.isOn = isOn ?? { machine.isSetUp }
        self.client = client ?? { machine.client }
        self.writer = writer ?? { MachineGitHub.writer(repo: $0, in: machine.github.accounts) }
        self.origin = origin
        self.git = git
        self.listed = listed ?? { repo in
            let lists = [machine.github.all, machine.github.inbox].compactMap { $0 }
            return lists.flatMap(\.prs).filter { $0.repo.caseInsensitiveCompare(repo) == .orderedSame }
                .map { GitHubRef(number: $0.number, title: $0.title, kind: .pull) }
        }
    }

    // MARK: What it serves

    /// A folder's repository ("owner/name") when the machine serves it.
    func repo(of folder: URL) -> String? {
        guard isOn(), let ref = origin(folder), GitHubHost.isDotCom(ref.host) else { return nil }
        return Self.name(ref.owner, ref.name)
    }

    /// The same for a pull request's link, else its session's folder.
    func repo(link: URL?, folder: URL) -> String? {
        guard let link else { return repo(of: folder) }
        guard isOn(), link.host().map(GitHubHost.isDotCom) == true else { return nil }
        let parts = link.pathComponents.filter { $0 != "/" }
        return parts.count >= 2 ? Self.name(parts[0], parts[1]) : nil
    }

    /// Only what GitHub takes as names: a link may be an agent's, and these become a route's parts.
    private nonisolated static func name(_ owner: String, _ name: String) -> String? {
        [owner, name].allSatisfy { $0.wholeMatch(of: /[A-Za-z0-9._-]+/) != nil && $0 != "." && $0 != ".." } ? "\(owner)/\(name)" : nil
    }

    // MARK: The PR tab

    /// The session's linked pull request, else its branch's own.
    func session(link: URL?, folder: URL) async -> SessionPullRequest? {
        guard let repo = repo(link: link, folder: folder) else { return nil }
        var number = link.flatMap { ComposerGit.pullRequestNumber(from: $0.absoluteString) }
        if link == nil, let branch = await branch(folder) { number = (try? await client().lookup(repo: repo, branch: branch))??.number }
        guard let number, let detail = try? await client().detail(repo: repo, number: number) else { return nil }
        return Self.session(detail)
    }

    nonisolated static func session(_ d: PrDetail) -> SessionPullRequest? {
        guard let url = URL(string: d.facts.url) else { return nil }
        let review: SessionPullRequest.Review = switch d.facts.reviewDecision {
        case "APPROVED": .approved
        case "CHANGES_REQUESTED": .changesRequested
        case "REVIEW_REQUIRED": .required
        default: .none
        }
        return SessionPullRequest(number: d.number, title: d.facts.title, url: url, isDraft: d.facts.isDraft, isOpen: d.state == .open,
                                  base: d.facts.baseRef, head: d.facts.headRef, review: review, hasConflicts: d.facts.mergeable == "CONFLICTING",
                                  checks: d.facts.checks.all.map { wire in
                                      let c = MachineGitHub.check(wire)
                                      return .init(name: c.name, state: c.verdict == .failed ? .failed : c.verdict == .pending ? .running : c.skipped ? .skipped : .passed, url: c.url)
                                  },
                                  threads: d.threads.filter { !$0.resolved }.map { t in
                                      .init(path: t.path ?? "", line: t.line, author: t.comments.first?.author ?? "someone",
                                            body: (t.comments.first?.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
                                  })
    }

    func ready(repo: String, number: Int) async throws {
        try refuse(repo)
        try await asked { try await $0.ready(repo: repo, number: number) }
    }

    // MARK: The composer

    /// Pushes the folder's branch with git, then has the machine open its pull request. With no account
    /// to open it as, nothing is pushed.
    func open(repo: String, folder: URL, title: String, body: String, base: String) async throws -> URL? {
        try refuse(repo)
        guard let branch = await branch(folder) else { throw ComposerGit.Failure(message: "No branch to open a pull request from.") }
        let dirty = try await git(ComposerGit.dirtyArgs(folder), folder)
        if let problem = ComposerGit.pullRequestProblem(dirty: dirty, branch: branch, base: base) { throw ComposerGit.Failure(message: problem) }
        _ = try await git(ComposerGit.pushArgs(folder, remote: "origin", branch: branch), folder)
        do {
            let opened = try await client().openPR(GitHubOpenPR(repo: MachineGitHub.wireRepo(repo), branch: branch, title: title, body: body, base: base))
            return URL(string: opened.url)
        } catch {
            throw GitActions.Failure(message: "\(branch) is pushed, but its pull request wasn't opened: \(MachineGitHubDomain.words(error))")
        }
    }

    /// Its default branch is the checkout's word for the remote's; "main" when it has none.
    func repository(_ repo: String, folder: URL) async -> ComposerGit.Repository {
        let head = try? await git(["-C", folder.path, "symbolic-ref", "--short", "refs/remotes/origin/HEAD"], folder)
        let branch = head.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.hasPrefix("origin/") ? String($0.dropFirst(7)) : nil }
        return .init(name: repo, url: URL(string: "https://\(GitHubAccountList.host)/\(repo)")!, defaultBranch: branch ?? "main")
    }

    /// A pull request's link by its number, once it is there.
    func link(_ number: Int, repo: String) async throws -> URL {
        let detail = try await asked { try await $0.detail(repo: repo, number: number) }
        guard let url = URL(string: detail.facts.url) else { throw ComposerGit.Failure(message: "No such pull request.") }
        return url
    }

    // MARK: @

    /// The open issues and pull requests a search finds, newest first, and the pull requests the machine
    /// lists already. The machine answers twenty of each.
    func refs(_ repo: String, query: String) async -> [GitHubRef] {
        let client = client(), words = (query + " state:open").trimmingCharacters(in: .whitespaces)
        func search(_ kind: IssueKind, _ as: GitHubRef.Kind) async -> [GitHubRef] {
            let found = (try? await client.search(repo: repo, kind: kind, query: words)) ?? []
            return found.filter { $0.state == "open" }.map { GitHubRef(number: $0.number, title: $0.title, kind: `as`) }
        }
        let issues = await search(.issue, .issue), pulls = await search(.pr, .pull)
        var seen: Set<Int> = []
        return (issues + pulls + listed(repo)).filter { seen.insert($0.number).inserted }
    }

    // MARK: A ticket's branch

    enum Ticket: Equatable {
        case found(BoardPullRequest)
        case none
        var pullRequest: BoardPullRequest? { if case .found(let pr) = self { pr } else { nil } }
    }

    /// A ticket's pull request: the one known read by its number, else the one open on its branch; nil
    /// when that couldn't be read, so nothing changes.
    func ticket(branch: String, repo: String, known: BoardPullRequest?) async -> Ticket? {
        do {
            var ended: BoardPullRequest?
            if let known {
                let pr = Self.board(try await client().detail(repo: repo, number: known.number))
                if let pr, pr.state == .open || pr.state == .draft { return .found(pr) }
                ended = pr
            }
            guard let open = try await client().lookup(repo: repo, branch: branch) else { return ended.map(Ticket.found) ?? Ticket.none }
            return Self.board(try await client().detail(repo: repo, number: open.number)).map(Ticket.found)
        } catch { return nil }
    }

    nonisolated static func board(_ d: PrDetail) -> BoardPullRequest? {
        guard let url = URL(string: d.facts.url) else { return nil }
        let state: BoardPullRequest.State = switch d.state {
        case .merged: .merged
        case .closed: .closed
        case .open, .unknown: d.facts.isDraft ? .draft : .open
        }
        let checks: BoardPullRequest.Checks = switch d.facts.checks.state {
        case .failure: .failing
        case .pending: .running
        case .success: .passing
        case .none, .unknown: .none
        }
        return BoardPullRequest(number: d.number, url: url, state: state, checks: checks,
                                additions: d.files.reduce(0) { $0 + $1.additions }, deletions: d.files.reduce(0) { $0 + $1.deletions })
    }

    // MARK: Asking

    private func branch(_ folder: URL) async -> String? {
        let out = try? await git(ComposerGit.currentArgs(folder), folder)
        return out.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty || $0 == "HEAD" ? nil : $0 }
    }

    /// With no account to send it as, nothing is.
    private func refuse(_ repo: String) throws {
        if let why = writer(repo).refusal { throw GitActions.Failure(message: why.sentence + ".") }
    }

    private func asked<T>(_ call: (MachineClient) async throws -> T) async throws -> T {
        do { return try await call(client()) } catch { throw GitActions.Failure(message: MachineGitHubDomain.words(error)) }
    }
}
#endif
