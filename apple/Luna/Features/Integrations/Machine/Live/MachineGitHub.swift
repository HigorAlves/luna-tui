#if !APPSTORE
import Foundation
import LunaMachine

// MARK: - MachineGitHub
// The Luna machine's PRs as the snapshot every GitHub reader in Luna already
// reads (Git, the notch's Inbox, the board's sync, Up next, the buddy), so none
// of them changes when the machine is the source. Pure: the machine's answer
// in, Luna's shapes out. What the machine decided rides along as
// `GitHubPullRequest.machine`; Luna draws it and decides none of it.

enum MachineGitHub {
    /// The inbox as Luna's snapshot. The machine says which PRs are yours, so
    /// their authors stand in for the logins it doesn't send.
    nonisolated static func snapshot(_ inbox: PrSnapshot) -> GitHubSnapshot {
        let prs = pullRequests(inbox)
        let byID = Dictionary(prs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let mine = inbox.prs.filter(\.mine).compactMap { byID[$0.id] }
        let asked = inbox.prs.filter(\.reviewRequested).compactMap { byID[$0.id] }
        var logins: [String] = []
        for p in inbox.prs where p.mine && !logins.contains(where: { $0.caseInsensitiveCompare(p.author) == .orderedSame }) {
            logins.append(p.author)
        }
        var snapshot = GitHubSnapshot(login: logins.first ?? "", myPullRequests: mine, myPullRequestCount: mine.count,
                                      reviewRequests: asked, reviewRequestCount: asked.count)
        snapshot.logins = logins
        return snapshot
    }

    /// Every open PR in the repos you reach (Git's All repos): every one is listed,
    /// yours or not, so none is dropped for asking nothing of you.
    nonisolated static func allSnapshot(_ all: PrSnapshot) -> GitHubSnapshot {
        let prs = pullRequests(all)
        var snapshot = GitHubSnapshot(login: "", myPullRequests: prs, myPullRequestCount: prs.count,
                                      reviewRequests: prs.filter { p in all.prs.contains { $0.id == p.id && $0.reviewRequested } },
                                      reviewRequestCount: 0)
        var logins: [String] = []
        for p in all.prs where p.mine && !logins.contains(where: { $0.caseInsensitiveCompare(p.author) == .orderedSame }) { logins.append(p.author) }
        snapshot.logins = logins
        return snapshot
    }

    /// A list's PRs, each marked while the machine clones its repository.
    private nonisolated static func pullRequests(_ list: PrSnapshot) -> [GitHubPullRequest] {
        let cloning = Set((list.clones ?? []).filter { $0.state == .cloning }.map { $0.repo.lowercased() })
        return list.prs.compactMap { wire in
            var pr = pullRequest(wire)
            pr?.machine?.cloning = cloning.contains(wire.repo.lowercased())
            return pr
        }
    }

    /// One PR as Luna's; nil when its link isn't one.
    nonisolated static func pullRequest(_ p: MachinePullRequest) -> GitHubPullRequest? {
        guard let url = URL(string: p.url) else { return nil }
        var pr = GitHubPullRequest(
            repository: p.repo, number: p.number, title: p.title, url: url,
            author: GitHubLogin.author(p.author), branch: p.headRef, isDraft: p.isDraft,
            updatedAt: date(p.updatedAt) ?? .distantPast, checks: checks(p.checks.state),
            review: .init(decision: p.reviewDecision),
            hasConflicts: p.mergeable == "CONFLICTING" || p.mergeState == "DIRTY")
        pr.base = p.baseRef
        pr.mergeState = .init(p.mergeState)
        pr.mergeable = .init(p.mergeable)
        pr.fromFork = p.fromFork
        pr.checkList = p.checks.all.map(check)
        pr.checkTotal = p.checks.total
        pr.unresolvedThreads = p.unresolvedThreads
        pr.threadsComplete = p.threadsComplete ?? true
        pr.createdAt = p.createdAt.flatMap(date) ?? .distantPast
        pr.reviewRequestedAt = p.reviewRequestedAt.flatMap(date)
        pr.machine = facts(p)
        return pr
    }

    /// What the machine decided, in Luna's words for its groups and actions.
    nonisolated static func facts(_ p: MachinePullRequest) -> MachinePullFacts {
        var facts = MachinePullFacts(split: split(p.split), checkout: p.localPath.map { URL(fileURLWithPath: $0) })
        for state in p.actions ?? [] {
            guard let action = action(state.action) else { continue }
            // Refused is refused, said or not: an action is never offered because the machine gave no words.
            if !state.allowed { facts.blockers[action] = state.reason ?? "the Harness says it can't run now" }
            if state.needsClone { facts.needsClone.insert(action) }
        }
        if let task = p.task, let action = action(task.route) {
            facts.job = .init(id: task.id, state: task.state, action: action)
        }
        facts.account = switch p.account {
        case .unsaid: .unsaid
        case .notChosen: .notChosen
        case .id(let id): .id(id)
        }
        facts.mine = p.mine
        facts.head = p.headSha
        facts.myReview = p.myReview.map { MyReviewFacts(verdict: verdict($0.state), at: date($0.submittedAt)) }
        facts.updatedSinceMyReview = p.updatedSinceMyReview ?? false
        return facts
    }

    /// Who a write on it goes as: the account its repository is routed to, asked as it is sent. With none,
    /// why it isn't sent.
    nonisolated static func writer(_ pr: GitHubPullRequest, in list: GitHubAccountList?) -> MachineWriter {
        guard list != nil || pr.machine?.account != .notChosen else { return .refused(notChosen(pr.repository)) }
        return writer(repo: pr.repository, in: list)
    }

    nonisolated static func writer(repo: String, in list: GitHubAccountList?) -> MachineWriter {
        switch list?.route(repo) {
        case nil: .unsaid
        case .account(let id): list?.account(id)?.login.map(MachineWriter.login) ?? .unsaid
        case .notChosen: .refused(notChosen(repo))
        case .gone: .refused("the account chosen for \(repo) is not connected any more: choose another one in Settings → Integrations → GitHub")
        case .noAccounts: .refused("no GitHub account is connected: add one in Settings → Integrations → GitHub")
        }
    }

    private nonisolated static func notChosen(_ repo: String) -> String {
        "no GitHub account is chosen for \(repo): choose one in Settings → Integrations → GitHub"
    }

    /// The accounts, each as its last poll left it, with what the inbox holds of its.
    nonisolated static func readers(_ list: GitHubAccountList?, inbox: PrSnapshot?) -> [MachineReader] {
        (list?.accounts ?? []).map { account in
            let state = inbox?.accounts?.first { $0.id == account.id }
            let its = inbox?.prs.filter { $0.account == .id(account.id) } ?? []
            return MachineReader(id: account.id, login: account.login, error: state.map(\.error) ?? account.error,
                                 readAt: (state.map(\.polledAt) ?? account.polledAt).flatMap(date),
                                 pulls: its.count, reviews: its.filter(\.reviewRequested).count)
        }
    }

    /// The machine's activity as the buddy's events, each on its PR as the snapshot holds it.
    nonisolated static func events(_ activity: [PrActivity], in snapshot: GitHubSnapshot) -> [GitHubActivity.Event] {
        let prs = Dictionary((snapshot.myPullRequests + snapshot.reviewRequests).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return activity.compactMap { a in
            guard let pr = prs["\(a.repo)#\(a.number)"] else { return nil }
            switch a.kind {
            case .reviewRequested: return .reviewRequested(pr)
            case .checksFailed: return .checksFailed(pr)
            case .checksPassed: return .checksPassed(pr)
            case .readyToMerge: return .readyToMerge(pr)
            case .changesRequested: return .changesRequested(pr)
            case .unknown: return nil
            }
        }
    }

    /// Where a clone the machine runs stands: landed once a list shows the PR's checkout or the run ended well, failed in the machine's words.
    enum Clone: Equatable { case cloning, landed, failed(String) }

    /// `ignoring` holds the runs (by when each started) that were there before this request: an old
    /// failure is not this clone's.
    nonisolated static func clone(of repo: String, number: Int, in lists: [PrSnapshot], ignoring: Set<String> = []) -> Clone {
        for list in lists where list.prs.contains(where: { same($0.repo, repo) && $0.number == number && $0.localPath != nil }) { return .landed }
        for run in lists.flatMap({ $0.clones ?? [] }) where same(run.repo, repo) && !ignoring.contains(run.startedAt) {
            switch run.state {
            case .failed: return .failed(run.error ?? "The Harness couldn't clone \(repo).")
            case .done: return .landed
            case .cloning, .unknown: break
            }
        }
        return .cloning
    }

    /// A repository's clone runs the lists show, by when each started.
    nonisolated static func cloneRuns(of repo: String, in lists: [PrSnapshot]) -> Set<String> {
        Set(lists.flatMap { $0.clones ?? [] }.filter { same($0.repo, repo) }.map(\.startedAt))
    }

    private nonisolated static func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }

    /// "owner/name" as the machine's path-free forms take it: "github.com/owner/name".
    nonisolated static func wireRepo(_ nameWithOwner: String) -> String { "\(GitHubAccountList.host)/\(nameWithOwner)" }

    private nonisolated static func verdict(_ s: MyReview.State) -> MyReviewFacts.Verdict {
        switch s {
        case .approved: .approved
        case .changesRequested: .changesRequested
        case .commented: .commented
        case .dismissed: .dismissed
        case .unknown: .unknown
        }
    }

    nonisolated static func split(_ s: PrSplit) -> GitSplit? {
        switch s {
        case .reviewRequested: .reviewRequested
        case .readyToMerge: .readyToMerge
        case .ciFailed: .ciFailed
        case .ciRunning: .ciRunning
        case .changesRequested: .changesRequested
        case .mine: .mine
        case .unknown: nil
        }
    }

    nonisolated static func action(_ a: PrMenuAction) -> GitAction? {
        switch a {
        case .ciFix: .fixCI
        case .address: .answerThreads
        case .review: .review
        case .merge: .merge
        case .close: .close
        case .unknown: nil
        }
    }

    nonisolated static func action(_ route: PrTaskRoute) -> GitAction? {
        switch route {
        case .ciFix: .fixCI
        case .address: .answerThreads
        case .review: .review
        case .unknown: nil
        }
    }

    /// Luna's action as the machine's task route; nil for Merge, Close and Open.
    nonisolated static func route(_ action: GitAction) -> PrTaskRoute? {
        switch action {
        case .fixCI: .ciFix
        case .answerThreads: .address
        case .review: .review
        case .merge, .close, .openOnGitHub: nil
        }
    }

    nonisolated static func checks(_ state: ChecksState) -> GitHubPullRequest.Checks {
        switch state {
        case .success: .passing
        case .failure: .failing
        case .pending: .running
        case .none, .unknown: .none
        }
    }

    /// The machine sends each check with GitHub's word already; its verdict is read the same way.
    nonisolated static func check(_ c: PrCheck) -> GitHubCheck {
        let word = c.state.uppercased()
        let verdict: GitHubCheck.Verdict = GitHubCheck.runFailed.contains(word) || word == "ERROR" ? .failed
            : ["SUCCESS", "SKIPPED", "NEUTRAL"].contains(word) ? .passed : .pending
        return GitHubCheck(name: c.name, state: c.state, verdict: verdict, url: c.url.flatMap(URL.init(string:)))
    }

    nonisolated static func date(_ iso: String) -> Date? {
        let withFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return (try? Date(iso, strategy: .iso8601)) ?? (try? Date(iso, strategy: withFraction))
    }
}
#endif
