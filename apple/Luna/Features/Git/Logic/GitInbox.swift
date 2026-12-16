import Foundation

// MARK: - GitInbox
// Git, the window's third mode: your pull requests by what they need from
// you, ported from luna-tui's Pulls screen (machine/src/domain/pull-request.ts
// and board/src/pulls.rs). Every rule here is pure: the GitHub poll's
// snapshot goes in, the groups, rows, counts and what each action may do come
// out. Nothing is fetched, started or written from this file.

// The checks rolled up (`GitChecks`), the one ready-to-merge rule and
// `GitHubLogin` live with the poll's model, Models/GitHub.swift.

/// One pull request as Git shows it: the poll's facts and what Luna adds on
/// top (whose it is, where the machine has it checked out).
struct GitPull: Identifiable, Equatable, Sendable {
    let pr: GitHubPullRequest
    /// You opened it.
    let mine: Bool
    /// Your review (or your team's) is asked for.
    let reviewRequested: Bool
    let checks: GitChecks
    /// Its repository's folder on the machine; nil when there is none.
    var checkout: URL? = nil
    /// You reviewed it and it got new commits since: set only where the needs-you list adds it from the machine's all-list.
    var updatedSinceReview = false

    var id: String { pr.id }
    var split: GitSplit { GitInbox.split(self) }
    /// "luna-notch", the repository without its owner.
    var repoName: String { GitInbox.shortName(pr.repository) }
}

/// The one group a pull request lands in. Cases in luna-tui's tab order.
enum GitSplit: String, CaseIterable, Sendable {
    case reviewRequested, updatedSinceReview, readyToMerge, ciFailed, ciRunning, changesRequested, mine

    /// luna-tui's names.
    var label: String {
        switch self {
        case .reviewRequested: "Review requested"
        case .updatedSinceReview: "Updated since your review"
        case .readyToMerge: "Ready to merge"
        case .ciFailed: "CI failed"
        case .ciRunning: "CI running"
        case .changesRequested: "Changes requested"
        case .mine: "Mine"
        }
    }

    /// The sidebar's row.
    var sidebarLabel: String { self == .mine ? "Mine, waiting" : label }
    /// A section's header in the list.
    var sectionLabel: String { self == .mine ? "Mine, waiting on others" : label }

    /// The groups that count on the switch's badge and reach the notch.
    var needsMe: Bool { self != .mine && self != .ciRunning }

    var symbol: String {
        switch self {
        case .reviewRequested: "eye"
        case .updatedSinceReview: "arrow.triangle.2.circlepath"
        case .readyToMerge: "arrow.triangle.pull"
        case .ciFailed: "xmark.circle"
        case .ciRunning: "circle.dashed"
        case .changesRequested: "text.bubble"
        case .mine: "person"
        }
    }

    /// The list's order: what needs you most on top, the rest folded below.
    static let sectionOrder: [GitSplit] = [.reviewRequested, .updatedSinceReview, .ciFailed, .changesRequested, .readyToMerge, .ciRunning, .mine]
}

/// What can be done to a pull request, as the actions menu lists it.
enum GitAction: String, CaseIterable, Sendable {
    case fixCI, answerThreads, review, merge, close, openOnGitHub

    var title: String {
        switch self {
        case .fixCI: "Fix CI"
        case .answerThreads: "Answer threads"
        case .review: "Review it"
        case .merge: "Merge"
        case .close: "Close without merging…"
        case .openOnGitHub: "Open on GitHub"
        }
    }

    /// The key that runs it from the list (luna-tui's m c v t X, and o).
    var key: Character {
        switch self {
        case .fixCI: "c"
        case .answerThreads: "t"
        case .review: "v"
        case .merge: "m"
        case .close: "X"
        case .openOnGitHub: "o"
        }
    }

    /// The key as its keycap shows it.
    var keyLabel: String { self == .close ? "⇧X" : String(key).uppercased() }

    var symbol: String {
        switch self {
        case .fixCI: "hammer"
        case .answerThreads: "text.bubble"
        case .review: "eye"
        case .merge: "arrow.triangle.pull"
        case .close: "minus.circle"
        case .openOnGitHub: "arrow.up.right.square"
        }
    }

    /// What it does, under its title when it can run.
    var does: String? {
        switch self {
        case .fixCI: "An agent reads the red run and pushes a fix"
        case .answerThreads: "An agent answers every unresolved thread and pushes"
        case .review: "Line comments drafted; the verdict waits for you"
        case .merge: "The repo's method; asks first"
        case .close: "Asks first; the branch stays"
        case .openOnGitHub: nil
        }
    }

    /// An agent's job: a session started in the repository.
    var isAgent: Bool { self == .fixCI || self == .answerThreads || self == .review }

    /// The row's tag while an agent does it.
    var working: String {
        switch self {
        case .fixCI: "Fixing CI"
        case .answerThreads: "Answering threads"
        case .review: "Reviewing"
        case .merge: "Merging"
        case .close: "Closing"
        case .openOnGitHub: ""
        }
    }

    /// The actions menu, in its order; a divider sits after `review`.
    static let menu: [GitAction] = [.fixCI, .answerThreads, .review, .merge, .close, .openOnGitHub]
    /// The inspector's "Hand to an agent", before the ones that can run are lifted.
    static let agents: [GitAction] = [.fixCI, .answerThreads, .review]
}

/// What the list shows: the inbox, one group, or one repository.
enum GitView: Hashable, Sendable {
    case needsYou
    case split(GitSplit)
    case repository(String)
    /// Every open PR in the repos you reach, newest first (the Luna machine's all-list).
    case allRepos
    /// One of the machine's accounts' (its id), where several read GitHub.
    case account(String)
}

/// One group of rows in the list.
struct GitSection: Equatable, Sendable, Identifiable {
    let split: GitSplit
    let pulls: [GitPull]
    /// Not waiting on you: shown folded at the bottom.
    let folded: Bool
    var id: GitSplit { split }
}

/// A repository in the sidebar.
struct GitRepository: Equatable, Sendable, Identifiable {
    /// "owner/name".
    let name: String
    let count: Int
    let hasCheckout: Bool
    var id: String { name }
    var shortName: String { GitInbox.shortName(name) }
}

enum GitInbox {
    // MARK: Pull requests

    /// Every pull request the poll read, once each: yours, then the ones
    /// asking for your review.
    nonisolated static func pulls(_ snapshot: GitHubSnapshot) -> [GitPull] {
        let asked = Set(snapshot.reviewRequests.map(\.id))
        var seen: Set<String> = []
        return (snapshot.myPullRequests + snapshot.reviewRequests).compactMap { pr in
            guard seen.insert(pr.id).inserted else { return nil }
            // Read as one of several accounts, it is that account's or not, whoever of yours wrote it.
            let mine = pr.machine?.mine ?? snapshot.isMine(pr.author)
            // The machine's checkout is the one its agents act in.
            return GitPull(pr: pr, mine: mine, reviewRequested: asked.contains(pr.id), checks: GitChecks.of(pr),
                           checkout: pr.machine?.checkout)
        }
    }

    /// The inbox's pull requests, plus the ones in the machine's all-list that you reviewed and that got new commits
    /// since (GitHub does not ask for your review again), each once: one already in the inbox stays as it is there.
    nonisolated static func pulls(_ inbox: GitHubSnapshot, updatedSince all: GitHubSnapshot?) -> [GitPull] {
        let base = pulls(inbox)
        guard let all else { return base }
        var seen = Set(base.map(\.id))
        let added: [GitPull] = pulls(all).compactMap { p in
            guard p.pr.machine?.updatedSinceMyReview == true, !p.mine, !p.reviewRequested, seen.insert(p.id).inserted else { return nil }
            var pull = p
            pull.updatedSinceReview = true
            return pull
        }
        return base + added
    }

    /// "You commented, 3 d ago · new commits since": what you did, when, and that it moved on.
    nonisolated static func reviewNote(_ review: MyReviewFacts, now: Date) -> String {
        let did = switch review.verdict {
        case .commented: "commented"
        case .changesRequested: "requested changes"
        case .approved: "approved"
        case .dismissed, .unknown: "reviewed"
        }
        let when = review.at.map { ", \(age($0, now: now)) ago" } ?? ""
        return "You \(did)\(when) · new commits since"
    }

    /// Where the Harness has a pull request's repository: its folder (opened from here only when the Harness runs on
    /// this Mac, else only named), a clone under way, or none (a clone, from your click).
    enum Checkout: Equatable, Sendable { case at(URL, opens: Bool), cloning, none }

    nonisolated static func checkout(_ p: GitPull, harnessOnThisMac: Bool) -> Checkout {
        if let folder = p.checkout { return .at(folder, opens: harnessOnThisMac) }
        return p.pr.machine?.cloning == true ? .cloning : .none
    }

    /// A folder as the inspector names it: "~/Developer/discover" under the home folder.
    nonisolated static func shortPath(_ folder: URL, home: String) -> String {
        let path = folder.path
        guard path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }

    /// Git's Ready to merge, the one rule (`GitHubPullRequest.isReadyToMerge`):
    /// GitHub's merge state decides, luna-tui's rule stands in while it has not said.
    nonisolated static func readyToMerge(_ p: GitPull) -> Bool {
        p.pr.isReadyToMerge(checks: p.checks)
    }

    /// The one group a pull request lands in. A teammate's is Review
    /// requested or nothing; yours runs CI failed > Changes requested (or an
    /// unresolved thread) > Ready to merge > CI running > Mine.
    nonisolated static func split(_ p: GitPull) -> GitSplit {
        if p.updatedSinceReview, !p.reviewRequested { return .updatedSinceReview }
        // The machine decides when it read the PR; a group this Luna doesn't know falls back on the rule below.
        if let decided = p.pr.machine?.split { return decided }
        guard p.mine else { return p.reviewRequested ? .reviewRequested : .mine }
        if p.checks.state == .failure { return .ciFailed }
        // Threads cut short count as open: the ones not read may be.
        if p.pr.review == .changesRequested || p.pr.threadsMayBeOpen { return .changesRequested }
        if readyToMerge(p) { return .readyToMerge }
        if p.checks.state == .pending { return .ciRunning }
        return .mine
    }

    /// A group's pull requests, oldest first: the one waiting longest on top.
    nonisolated static func items(_ pulls: [GitPull], in split: GitSplit) -> [GitPull] {
        oldestFirst(pulls.filter { $0.split == split })
    }

    nonisolated static func newestFirst(_ pulls: [GitPull]) -> [GitPull] {
        pulls.indices.sorted { pulls[$0].pr.updatedAt != pulls[$1].pr.updatedAt ? pulls[$0].pr.updatedAt > pulls[$1].pr.updatedAt : $0 < $1 }.map { pulls[$0] }
    }

    nonisolated static func oldestFirst(_ pulls: [GitPull]) -> [GitPull] {
        let since = pulls.map(waitingSince)
        return pulls.indices.sorted { since[$0] != since[$1] ? since[$0] < since[$1] : $0 < $1 }.map { pulls[$0] }
    }

    /// Since when it has waited: for a teammate's asking your review, since
    /// your review was asked; for the rest, since it was opened. A pull
    /// request read without either falls back on its last update.
    nonisolated static func waitingSince(_ p: GitPull) -> Date {
        let opened = p.pr.createdAt == .distantPast ? p.pr.updatedAt : p.pr.createdAt
        return p.reviewRequested && !p.mine ? p.pr.reviewRequestedAt ?? opened : opened
    }

    /// How many sit in each group.
    nonisolated static func counts(_ pulls: [GitPull]) -> [GitSplit: Int] {
        var out = Dictionary(uniqueKeysWithValues: GitSplit.allCases.map { ($0, 0) })
        for p in pulls { out[p.split, default: 0] += 1 }
        return out
    }

    /// Review requested, oldest first: the group Git's sidebar counts, and
    /// what Up next and the buddy count (never your own PR, though a team
    /// you are in is asked to review it).
    nonisolated static func reviewRequested(_ snapshot: GitHubSnapshot) -> [GitPull] {
        items(pulls(snapshot), in: .reviewRequested)
    }

    /// How much of each search the poll listed: "100 of 125" when cut short.
    nonisolated static func listed(_ snapshot: GitHubSnapshot) -> (mine: GitListed, reviews: GitListed) {
        (snapshot.mineListed, snapshot.reviewsListed)
    }

    /// The switch's badge: the pull requests waiting on you.
    nonisolated static func needsYouCount(_ pulls: [GitPull]) -> Int {
        pulls.filter { $0.split.needsMe }.count
    }

    // MARK: The list

    /// The pull requests a view shows, before it is cut into sections.
    nonisolated static func pulls(_ pulls: [GitPull], in view: GitView) -> [GitPull] {
        switch view {
        case .needsYou, .allRepos: pulls
        case .split(let s): pulls.filter { $0.split == s }
        case .repository(let r): pulls.filter { $0.pr.repository.caseInsensitiveCompare(r) == .orderedSame }
        case .account(let id): pulls.filter { $0.pr.machine?.account == .id(id) }
        }
    }

    /// The list's sections: the groups that need you open in the study's
    /// order, the two that don't folded at the bottom. Empty groups are left out.
    nonisolated static func sections(_ all: [GitPull], in view: GitView) -> [GitSection] {
        let shown = pulls(all, in: view)
        return GitSplit.sectionOrder.compactMap { split in
            // All repos is for browsing what just opened: newest first, as the board's tab lists it.
            let rows = view == .allRepos ? newestFirst(shown.filter { $0.split == split }) : items(shown, in: split)
            guard !rows.isEmpty else { return nil }
            return GitSection(split: split, pulls: rows, folded: view == .needsYou && !split.needsMe)
        }
    }

    /// How many pull requests the band counts for a view: in the inbox, the
    /// ones waiting on you.
    nonisolated static func count(_ all: [GitPull], in view: GitView) -> Int {
        let shown = pulls(all, in: view)
        return view == .needsYou ? needsYouCount(shown) : shown.count
    }

    /// The band's title.
    nonisolated static func title(_ view: GitView, readers: [MachineReader] = []) -> String {
        switch view {
        case .needsYou: "Needs you"
        case .split(let s): s.sidebarLabel
        case .repository(let r): shortName(r)
        case .allRepos: "All repos"
        case .account(let id): readers.first { $0.id == id }?.name ?? "An account"
        }
    }

    /// "5 pull requests · oldest first".
    /// "5 pull requests from 2 accounts · oldest first" where accounts mix.
    nonisolated static func subtitle(count: Int, view: GitView = .needsYou, accounts: Int = 0) -> String {
        (count == 1 ? "1 pull request" : "\(count) pull requests") + (accounts > 1 && count > 0 ? " from \(accounts) accounts" : "") + (view == .allRepos ? " · newest first" : " · oldest first")
    }

    /// How many accounts read what a view counts.
    nonisolated static func accounts(_ all: [GitPull], in view: GitView) -> Int {
        let counted = pulls(all, in: view).filter { view != .needsYou || $0.split.needsMe }
        return Set(counted.compactMap { if case .id(let id) = $0.pr.machine?.account { id } else { nil } }).count
    }

    /// The repositories with pull requests open, most first.
    nonisolated static func repositories(_ pulls: [GitPull]) -> [GitRepository] {
        var counts: [String: Int] = [:], names: [String: String] = [:], checkout: [String: Bool] = [:]
        for p in pulls {
            let key = p.pr.repository.lowercased()
            counts[key, default: 0] += 1
            names[key] = names[key] ?? p.pr.repository
            checkout[key] = (checkout[key] ?? false) || p.checkout != nil
        }
        return counts.keys.map { GitRepository(name: names[$0]!, count: counts[$0]!, hasCheckout: checkout[$0]!) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.shortName.lowercased() < $1.shortName.lowercased() }
    }

    /// "Nothing needs you": what is left, in a few words.
    nonisolated static func nothingLine(_ pulls: [GitPull]) -> String {
        let c = counts(pulls)
        let running = c[.ciRunning] ?? 0, waiting = c[.mine] ?? 0
        var parts: [String] = []
        if running > 0 { parts.append("\(running) running") }
        if waiting > 0 { parts.append("\(waiting) of yours waiting on others") }
        return parts.isEmpty ? "No pull request is open." : parts.joined(separator: ", ") + "."
    }

    /// Whether a pull request matches what is typed in "Find a pull request":
    /// its number, title, repository or author.
    nonisolated static func matches(_ p: GitPull, query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return true }
        if let n = Int(q.hasPrefix("#") ? String(q.dropFirst()) : q) { return p.pr.number == n }
        return [p.pr.title, p.pr.repository, author(p.pr)].contains { $0.lowercased().contains(q) }
    }

    // MARK: Actions

    /// Why an action is off for this pull request, or nil when it can run: the machine says why, in its words
    /// (its refusals mirror GitHub's), and Open on GitHub is never off.
    nonisolated static func blocker(_ p: GitPull, _ action: GitAction) -> String? {
        guard action != .openOnGitHub else { return nil }
        return p.pr.machine?.blockers[action]
    }

    /// Whether the action is off only for want of a checkout: it can run
    /// once the machine has cloned the repository. The machine says it itself; its reason's words are never matched.
    nonisolated static func needsClone(_ p: GitPull, _ action: GitAction) -> Bool {
        guard let machine = p.pr.machine else { return false }
        return action.isAgent && machine.needsClone.contains(action)
    }

    /// Why an action can't run from this build: the App Store build reads
    /// GitHub but starts no program and writes to no repository.
    nonisolated static func blocker(_ p: GitPull, _ action: GitAction, directBuild: Bool) -> String? {
        if !directBuild, action != .openOnGitHub { return "needs Luna's direct build" }
        if needsClone(p, action) { return nil }
        return blocker(p, action)
    }

    /// "Off: checks are green", or what it does when it can run.
    nonisolated static func line(_ p: GitPull, _ action: GitAction, directBuild: Bool = true) -> String? {
        if let why = blocker(p, action, directBuild: directBuild) { return "Off: " + why }
        if needsClone(p, action) { return "No checkout on the Harness: it clones it first" }
        return action.does
    }

    /// The inspector's "Hand to an agent": the ones that can run first, the
    /// rest greyed below in the menu's order.
    nonisolated static func agentActions(_ p: GitPull, directBuild: Bool = true) -> [GitAction] {
        GitAction.agents.filter { blocker(p, $0, directBuild: directBuild) == nil }
            + GitAction.agents.filter { blocker(p, $0, directBuild: directBuild) != nil }
    }

    /// The action a key runs on the list: c t v m X o.
    nonisolated static func action(forKey key: Character) -> GitAction? {
        GitAction.allCases.first { $0.key == key }
    }

    // MARK: Words

    enum Tone: Equatable, Sendable { case plain, red, green }

    /// Why it's here, in a few words: "Waiting on your review",
    /// "lint failed · 6/7", "2 unresolved threads", "Approved · 7/7".
    nonisolated static func reason(_ p: GitPull, now: Date? = nil) -> (text: String, tone: Tone) {
        let c = p.checks
        let tally = c.total > 0 ? " · \(c.passed)/\(c.total)" : ""
        switch p.split {
        case .reviewRequested:
            return ("Waiting on your review", .plain)
        case .updatedSinceReview:
            guard let review = p.pr.machine?.myReview, let now else { return ("New commits since your review", .plain) }
            return (reviewNote(review, now: now), .plain)
        case .ciFailed:
            let what = c.failed.count == 1 ? "\(c.failed[0].name) failed" : c.failed.isEmpty ? "Checks failed" : "\(c.failed.count) checks failed"
            return (what + tally, .red)
        case .changesRequested:
            let n = p.pr.unresolvedThreads
            if !p.pr.threadsComplete { return (n == 0 ? "Threads not all read" : "\(n)+ unresolved threads", .plain) }
            return (n == 0 ? "Changes requested" : n == 1 ? "1 unresolved thread" : "\(n) unresolved threads", .plain)
        case .readyToMerge:
            return ((p.pr.review == .approved ? "Approved" : "Mergeable") + tally, .green)
        case .ciRunning:
            return ("Checks running" + tally, .plain)
        case .mine:
            if !p.mine { return ("Not asked of you", .plain) }
            if p.pr.isDraft || p.pr.mergeState == .draft { return ("Draft", .plain) }
            if p.pr.mergeState == .dirty || p.pr.hasConflicts { return ("Has conflicts", .plain) }
            if p.pr.mergeState == .behind { return ("Behind \(p.pr.base.isEmpty ? "its base" : p.pr.base)", .plain) }
            if p.pr.review == .required { return ("Waiting on a review", .plain) }
            return ("Waiting on others", .plain)
        }
    }

    /// The inspector's checks card: its title and "5 of 5".
    nonisolated static func checksCard(_ c: GitChecks) -> (title: String, tally: String?) {
        let tally = c.total > 0 ? "\(c.passed) of \(c.total)" : nil
        switch c.state {
        case .success: return ("Checks passed", tally)
        case .failure:
            // Cut short, the red one may be among those not read.
            if c.failed.isEmpty { return ("Checks failed", tally) }
            return (c.failed.count == 1 ? "1 check failed" : "\(c.failed.count) checks failed", tally)
        case .pending: return ("Checks running", tally)
        case .none: return ("No checks", nil)
        }
    }

    /// The inspector's review card: its title and the line under it.
    nonisolated static func reviewCard(_ p: GitPull) -> (title: String, detail: String) {
        let n = p.pr.unresolvedThreads, more = p.pr.threadsComplete ? "" : "+"
        let threads = n == 1 && more.isEmpty ? "1 thread" : "\(n)\(more) threads"
        let unresolved = n == 1 && more.isEmpty ? "1 unresolved thread" : "\(n)\(more) unresolved threads"
        if p.reviewRequested && !p.mine {
            let state: String = switch p.pr.review {
            case .approved: "Approved by others"
            case .changesRequested: "Changes asked by others"
            default: "No review yet"
            }
            return ("Your review is requested", "\(state) · \(threads)")
        }
        switch p.pr.review {
        case .approved: return ("Approved", !p.pr.threadsMayBeOpen ? "No thread left open" : unresolved)
        case .changesRequested: return ("Changes requested", unresolved)
        case .required: return ("A review is required", "No review yet · \(threads)")
        case .none: return ("No review needed", !p.pr.threadsMayBeOpen ? "No thread open" : unresolved)
        }
    }

    /// The inspector's merge card, in GitHub's words: "Blocked" and "A
    /// required review is still missing.", with whether GitHub said so.
    nonisolated static func mergeCard(_ p: GitPull) -> (title: String, detail: String, githubSays: Bool) {
        let base = p.pr.base.isEmpty ? "its base" : p.pr.base
        switch p.pr.mergeState {
        case .blocked:
            let why: String
            if p.pr.review == .required || (p.reviewRequested && p.pr.review == .none) { why = "A required review is still missing." }
            else if p.pr.review == .changesRequested { why = "Changes were requested." }
            else if p.checks.state == .failure { why = "A required check failed." }
            else if p.checks.state == .pending { why = "A required check is still running." }
            else { why = "A required review or check is still missing." }
            return ("Blocked", why, true)
        case .behind: return ("Behind", "The branch is behind \(base); update it first.", true)
        case .dirty: return ("Conflicts", "The branch has conflicts with \(base).", true)
        case .draft: return ("Draft", "Still a draft.", true)
        case .unstable:
            return ("Mergeable", p.checks.state == .pending
                    ? "A check that isn't required is still running." : "A check that isn't required is red.", true)
        case .clean, .hasHooks: return ("Ready to merge", "Nothing stands in the way.", true)
        default:
            if p.pr.isDraft { return ("Draft", "Still a draft.", false) }
            return readyToMerge(p) ? ("Ready to merge", "Approved, green and mergeable.", false)
                : ("Not ready", "GitHub hasn't said yet whether it can merge.", false)
        }
    }

    /// The merge button's words.
    nonisolated static func mergeButton(_ p: GitPull) -> String {
        blocker(p, .merge) == nil ? "Merge" : "Merge · blocked"
    }

    /// "3 d", "5 h", "12 m": how long it has waited.
    nonisolated static func age(_ date: Date, now: Date) -> String {
        let m = max(0, Int(now.timeIntervalSince(date) / 60))
        switch m {
        case ..<60: return "\(max(1, m)) m"
        case ..<1440: return "\(m / 60) h"
        case ..<10080: return "\(m / 1440) d"
        case ..<43200: return "\(m / 10080) w"
        default: return "\(m / 43200) mo"
        }
    }

    /// The sidebar's foot: "GitHub read 2 m ago"; nil before any read.
    nonisolated static func readLine(_ at: Date?, now: Date) -> String? {
        guard let at else { return nil }
        return now.timeIntervalSince(at) < 60 ? "GitHub read just now" : "GitHub read \(age(at, now: now)) ago"
    }

    /// Two letters for an author's avatar (`GitHubLogin.initials`).
    nonisolated static func initials(_ login: String) -> String { GitHubLogin.initials(login) }

    /// Its author's login as Git writes it: "ghost" for an account deleted.
    nonisolated static func author(_ pr: GitHubPullRequest) -> String { GitHubLogin.author(pr.author) }

    /// The one "fix the checks" job, for every agent asked to: Git's Fix CI,
    /// the PR tab's Fix the check, the notch's Ask Claude to fix and a
    /// board ticket whose checks fail. `failed` names the red checks; empty
    /// when they weren't read.
    nonisolated static func fixChecksJob(number: Int, url: URL? = nil, failed: [String]) -> String {
        let what = failed.isEmpty ? "its checks" : (failed.count == 1 ? "the check " : "the checks ") + failed.joined(separator: ", ")
        return "On PR #\(number)\(url.map { " (\($0.absoluteString))" } ?? ""), \(what) failed. "
            + "Read the failing log (`gh pr checks \(number)`, then `gh run view --log-failed`), find the cause and fix it."
    }

    /// The job for a pull request as the poll read it.
    nonisolated static func fixChecksJob(_ pr: GitHubPullRequest) -> String {
        fixChecksJob(number: pr.number, url: pr.url, failed: GitChecks.of(pr).failed.map(\.name))
    }

    /// "luna-notch" from "HigorAlves/luna-notch".
    nonisolated static func shortName(_ repository: String) -> String {
        String(repository.split(separator: "/").last ?? Substring(repository))
    }

    /// A repository's colour: its board project's, else one of the board's
    /// palette chosen by its name, the same on every launch.
    nonisolated static func colorHex(_ repository: String, projects: [BoardProject] = []) -> String {
        let name = shortName(repository).lowercased()
        if let p = projects.first(where: { !$0.archived && $0.name.lowercased() == name }) { return BoardPalette.hex(p.hue) }
        // FNV-1a: Swift's own hash changes every launch.
        var h: UInt32 = 2166136261
        for b in name.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return BoardPalette.hex(Int(h % UInt32(BoardPalette.hexes.count)))
    }
}
