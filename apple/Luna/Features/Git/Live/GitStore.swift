import Foundation
import Observation
#if !APPSTORE
import LunaMachine
#endif

/// The board ticket a pull request is, as the inspector's card shows it:
/// read once when the pick changes, not on every draw.
struct GitTicketCard: Equatable, Sendable {
    let id: UUID
    /// "PAN-9", or its title when it has no number.
    let label: String
    let stage: String
    let title: String
}

/// Git's state in the window: what the list shows (a view, a search, a
/// repository) and the pull request picked. The pull requests themselves are
/// the Luna machine's snapshot (`IslandState.githubSnapshot`), read again on
/// Refresh; nothing here polls or keeps a timer.
///
/// The list is worked out once per change of what it depends on (the
/// snapshot, the pull requests merged or closed from here, the filters),
/// never per read.
@MainActor
@Observable
final class GitStore {
    static let shared = GitStore()

    @ObservationIgnored private let app: IslandState
    #if APPSTORE
    // The App Store build has no Luna machine.
    init(app: IslandState = .shared) {
        self.app = app
    }
    #else
    @ObservationIgnored private let machine: MachineConnection

    init(app: IslandState = .shared, machine: MachineConnection = .shared) {
        self.app = app
        self.machine = machine
    }
    #endif

    /// The sidebar's pick. A repository picked there that the Filter leaves
    /// out clears the Filter: the newer pick wins, the list is never empty
    /// for it.
    var view: GitView = .needsYou {
        didSet {
            guard view != oldValue else { return }
            if case .repository(let r) = view, let f = repository, f.caseInsensitiveCompare(r) != .orderedSame { repository = nil }
            listChanged()
        }
    }
    /// The pull request shown in the inspector (`GitHubPullRequest.id`).
    var selected: String?
    /// What is typed in "Find a pull request".
    var query = "" { didSet { if query != oldValue { listChanged() } } }
    /// The Filter's repository ("owner/name"), or nil for every one. Picked
    /// while the sidebar shows another repository, the sidebar follows it.
    var repository: String? {
        didSet {
            guard repository != oldValue else { return }
            if case .repository(let r) = view, let f = repository, f.caseInsensitiveCompare(r) != .orderedSame { view = .repository(f) }
            listChanged()
        }
    }
    /// The sections the user opened or folded against their default: a
    /// folded one (not waiting on you) opened, an open one folded.
    var toggled: Set<GitSplit> = [] { didSet { if toggled != oldValue { listChanged() } } }
    /// Pull requests merged or closed from here: gone from the list at once,
    /// whether or not the next poll has caught up.
    private(set) var hidden: Set<String> = [] { didSet { if hidden != oldValue { pullsChanged() } } }
    /// GitHub is being read again (Refresh).
    private(set) var refreshing = false

    @ObservationIgnored private var pullsCache: Derived?
    @ObservationIgnored private var listCache: Listed?
    @ObservationIgnored private var watching = false

    // MARK: The list, worked out once per change

    private struct Derived {
        let all: [GitPull]
        let counts: [GitSplit: Int]
        let needsYou: Int
        let repositories: [GitRepository]
    }

    private struct Listed {
        let sections: [GitSection]
        let order: [String]
        let count: Int
    }

    private var derived: Derived {
        let snapshot = app.githubSnapshot
        _ = hidden
        if let pullsCache { return pullsCache }
        watchSnapshot()
        let all = snapshot.map { GitInbox.pulls($0, updatedSince: app.githubAllSnapshot).filter { !hidden.contains($0.id) } } ?? []
        let made = Derived(all: all, counts: GitInbox.counts(all), needsYou: GitInbox.needsYouCount(all),
                           repositories: GitInbox.repositories(all))
        pullsCache = made
        return made
    }

    /// Git's All repos: every open PR in the repos you reach, from the Luna machine.
    private var allRepoPulls: [GitPull] {
        let snapshot = app.githubAllSnapshot
        _ = hidden
        watchSnapshot()
        if let allCache { return allCache }
        let made = snapshot.map { GitInbox.pulls($0).filter { !hidden.contains($0.id) } } ?? []
        allCache = made
        return made
    }
    @ObservationIgnored private var allCache: [GitPull]?
    @ObservationIgnored private var allSeen: GitHubSnapshot?

    private var listed: Listed {
        let all: [GitPull]
        if view == .allRepos || scopedToRepository {
            let seen = app.githubAllSnapshot
            if seen != allSeen { allSeen = seen; allCache = nil; listCache = nil }
            all = view == .allRepos ? allRepoPulls : Self.union(derived.all, allRepoPulls)
        } else {
            all = derived.all
        }
        _ = view; _ = query; _ = repository; _ = toggled
        if let listCache { return listCache }
        let sections = Self.sections(all, view: view, query: query, repository: repository)
        let kept = all.filter { p in
            GitInbox.matches(p, query: query) && (repository.map { p.pr.repository.caseInsensitiveCompare($0) == .orderedSame } ?? true)
        }
        let made = Listed(sections: sections, order: Self.order(sections, toggled: toggled), count: GitInbox.count(kept, in: view))
        listCache = made
        return made
    }

    /// Every pull request the last poll read, with what Luna knows on top.
    var pulls: [GitPull] { derived.all }
    /// The list the view is over: every repository's for All repos; for a repository (the sidebar's or the Filter's)
    /// every open pull request read there, the inbox's and the rest; else the inbox's.
    var shownPulls: [GitPull] {
        if view == .allRepos { return allRepoPulls }
        return scopedToRepository ? Self.union(derived.all, allRepoPulls) : derived.all
    }

    /// A repository is picked, in the sidebar or the Filter: its list is every open pull request in it, not the inbox's.
    private var scopedToRepository: Bool {
        if case .repository = view { return true }
        return repository != nil
    }

    /// The inbox's pull requests, then the rest of every repository's, each once (the inbox's as it is: it knows
    /// what asks you).
    nonisolated static func union(_ inbox: [GitPull], _ every: [GitPull]) -> [GitPull] {
        let ids = Set(inbox.map(\.id))
        return inbox + every.filter { !ids.contains($0.id) }
    }
    /// All repos' count in the sidebar.
    var allCount: Int { allRepoPulls.count }
    /// A row of the list shown, by id.
    func pull(_ id: String?) -> GitPull? { shownPulls.first { $0.id == id } ?? derived.all.first { $0.id == id } }
    /// How many sit in each group (the sidebar's counts).
    var counts: [GitSplit: Int] { derived.counts }
    /// The switch's badge.
    var needsYou: Int { derived.needsYou }
    /// The sidebar's repositories, most pull requests first.
    var repositories: [GitRepository] { derived.repositories }
    /// The list as shown: the view, narrowed by the search and the Filter.
    var sections: [GitSection] { listed.sections }
    /// The rows the arrows walk, top to bottom.
    var order: [String] { listed.order }
    /// The band's count for what is shown.
    var shownCount: Int { listed.count }

    /// The pull request picked, while it is shown: one the search, the
    /// Filter or a folded section hides is no pick, so no key acts on it.
    var pick: GitPull? {
        guard let selected, order.contains(selected) else { return nil }
        return pull(selected)
    }

    private func pullsChanged() {
        pullsCache = nil
        allCache = nil
        listCache = nil
    }

    /// The search, the Filter, the view or a section changed: a pick they
    /// hide moves to the first row shown.
    private func listChanged() {
        listCache = nil
        if let s = selected, !order.contains(s) { selected = order.first }
    }

    /// The snapshot is about to change: the list is worked out again at its
    /// next read.
    private func watchSnapshot() {
        guard !watching else { return }
        watching = true
        withObservationTracking {
            _ = app.githubSnapshot
            _ = app.githubAllSnapshot
        } onChange: { [weak self] in
            // IslandState is the main actor's: its changes, and so this, happen there.
            MainActor.assumeIsolated {
                guard let self else { return }
                self.watching = false
                self.pullsChanged()
                Task { @MainActor [weak self] in self?.snapshotLanded() }
            }
        }
    }

    private func snapshotLanded() {
        let state = app
        // All repos' list is gone (the machine off): Needs you, not an empty view.
        if view == .allRepos, state.githubAllSnapshot == nil { view = .needsYou }
        // An account's list, and the machine no longer reads with it (or at all).
        if case .account(let id) = view, !machineReads(account: id) { view = .needsYou }
        // Merged or closed here: forgotten once GitHub stops listing them.
        if let snapshot = state.githubSnapshot {
            let every = [snapshot, state.githubAllSnapshot].compactMap { $0 }
            let listed = Set(every.flatMap { $0.myPullRequests + $0.reviewRequests }.map(\.id))
            let still = hidden.intersection(listed)
            if still != hidden { hidden = still }
        }
        if let s = selected, !order.contains(s) { selected = order.first }
        watchSnapshot()
    }

    /// Whether the machine still reads with this account.
    private func machineReads(account id: String) -> Bool {
        #if APPSTORE
        false
        #else
        machine.github.readers.contains { $0.id == id }
        #endif
    }

    // MARK: Pure rules

    /// Whether a Luna machine is Luna's GitHub: Git, Pulls and every reader of its lists draw what it says.
    /// With none they ask for one ("Connect a Harness"), never a local fallback.
    @MainActor static var hasMachine: Bool {
        #if APPSTORE
        false
        #else
        MachineConnection.shared.isSetUp
        #endif
    }

    /// Whether this build can run Git's actions: the App Store build has no machine, so nothing to ask.
    /// The Harness runs on this Mac, so its checkouts are this Mac's folders: Show in Finder and New session here.
    var harnessOnThisMac: Bool {
        #if APPSTORE
        false
        #else
        (try? machine.client.endpoint.get())?.isLoopback == true
        #endif
    }

    nonisolated static var directBuild: Bool {
        #if APPSTORE
        false
        #else
        true
        #endif
    }

    /// The list as shown: the view, narrowed by the search and the Filter.
    nonisolated static func sections(_ pulls: [GitPull], view: GitView, query: String, repository: String?) -> [GitSection] {
        let kept = pulls.filter { p in
            GitInbox.matches(p, query: query)
                && (repository.map { p.pr.repository.caseInsensitiveCompare($0) == .orderedSame } ?? true)
        }
        return GitInbox.sections(kept, in: view)
    }

    /// Whether a section shows its rows: its default, unless the user toggled it.
    nonisolated static func isOpen(_ s: GitSection, toggled: Set<GitSplit>) -> Bool {
        s.folded ? toggled.contains(s.split) : !toggled.contains(s.split)
    }

    /// The rows the arrows walk: every open section's, top to bottom.
    nonisolated static func order(_ sections: [GitSection], toggled: Set<GitSplit>) -> [String] {
        sections.filter { isOpen($0, toggled: toggled) }.flatMap { $0.pulls.map(\.id) }
    }

    /// The next row up or down from `current`; the first when none is picked.
    nonisolated static func step(_ ids: [String], from current: String?, by delta: Int) -> String? {
        guard !ids.isEmpty else { return nil }
        guard let current, let i = ids.firstIndex(of: current) else { return delta < 0 ? ids.last : ids.first }
        return ids[min(ids.count - 1, max(0, i + delta))]
    }

    /// The board ticket a pull request is: the one whose session or branch the machine says has its link.
    nonisolated static func ticket(for pr: GitHubPullRequest, in board: Board) -> BoardTask? {
        board.tasks.first { $0.pullRequest?.url == pr.url }
    }

    /// The inspector's ticket card for a pull request.
    nonisolated static func ticketCard(for pr: GitHubPullRequest, in board: Board) -> GitTicketCard? {
        guard let t = ticket(for: pr, in: board) else { return nil }
        return GitTicketCard(id: t.id, label: board.displayId(of: t) ?? t.title,
                             stage: BoardLogic.stage(of: t).name, title: t.title)
    }

    // MARK: Showing

    /// Shows a pull request by its link: its group's view if the inbox would
    /// fold it, picked. False when the poll has not read it.
    @discardableResult
    func show(url: URL) -> Bool {
        guard let p = pulls.first(where: { $0.pr.url == url }) else { return false }
        query = ""
        if repository.map({ p.pr.repository.caseInsensitiveCompare($0) != .orderedSame }) ?? false { repository = nil }
        let elsewhere: Bool = switch view {
        case .needsYou: false
        case .allRepos: true
        case .split(let s): s != p.split
        case .repository(let r): p.pr.repository.caseInsensitiveCompare(r) != .orderedSame
        case .account(let id): p.pr.machine?.account != .id(id)
        }
        if elsewhere { view = .needsYou }
        // Its section open, whichever way it was.
        if view == .needsYou && !p.split.needsMe { toggled.insert(p.split) } else { toggled.remove(p.split) }
        selected = p.id
        return true
    }

    // MARK: Merged or closed from here

    /// Merged or closed from here: off the list now.
    func gone(_ pull: String) {
        hidden.insert(pull)
        if selected == pull { selected = order.first }
    }

    // MARK: Reading

    /// Refresh: the machine polls now, and All repos asks it for every repo.
    func refresh() {
        guard !refreshing, !HookServer.isTestHost else { return }
        #if !APPSTORE
        refreshing = true
        let all = view == .allRepos
        Task {
            let came = all ? await machine.github.refreshAll() : await machine.github.refresh()
            // A refusal is said by the offline card, in the machine's words.
            if case .refused(let why) = came { app.githubError = why }
            refreshing = false
        }
        #endif
    }
}
