import Foundation

/// One open pull request, as the notch shows it.
struct GitHubPullRequest: Identifiable, Equatable, Sendable {
    enum Checks: Equatable, Sendable {
        case passing, failing, running, none

        /// GitHub's `statusCheckRollup.state`.
        init(rollup: String?) {
            switch rollup {
            case "SUCCESS":             self = .passing
            case "FAILURE", "ERROR":    self = .failing
            case "PENDING", "EXPECTED": self = .running
            default:                    self = .none
            }
        }
    }

    enum Review: Equatable, Sendable {
        case approved, changesRequested, required, none

        /// GitHub's `reviewDecision`.
        init(decision: String?) {
            switch decision {
            case "APPROVED":          self = .approved
            case "CHANGES_REQUESTED": self = .changesRequested
            case "REVIEW_REQUIRED":   self = .required
            default:                  self = .none
            }
        }
    }

    /// GitHub's `mergeStateStatus`. A word this Luna doesn't know is kept as
    /// `other`, and anything that isn't a string reads as `unknown`: reading
    /// it never fails. A literal is GitHub's word, so fixtures can write "CLEAN".
    enum MergeState: Hashable, Sendable, Codable, ExpressibleByStringLiteral {
        case clean, hasHooks, unstable, blocked, behind, dirty, draft
        /// GitHub hasn't worked it out yet.
        case unknown
        case other(String)

        init(_ raw: String?) {
            switch raw?.uppercased() {
            case "CLEAN": self = .clean
            case "HAS_HOOKS": self = .hasHooks
            case "UNSTABLE": self = .unstable
            case "BLOCKED": self = .blocked
            case "BEHIND": self = .behind
            case "DIRTY": self = .dirty
            case "DRAFT": self = .draft
            case "UNKNOWN", nil, "": self = .unknown
            case let word?: self = .other(word)
            }
        }
        init(stringLiteral value: String) { self.init(value) }
        init(from decoder: Decoder) throws {
            self.init((try? decoder.singleValueContainer()).flatMap { try? $0.decode(String.self) })
        }
        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(rawValue)
        }

        var rawValue: String {
            switch self {
            case .clean: "CLEAN"
            case .hasHooks: "HAS_HOOKS"
            case .unstable: "UNSTABLE"
            case .blocked: "BLOCKED"
            case .behind: "BEHIND"
            case .dirty: "DIRTY"
            case .draft: "DRAFT"
            case .unknown: "UNKNOWN"
            case .other(let word): word
            }
        }
    }

    /// GitHub's `mergeable`, read as leniently as `MergeState`.
    enum Mergeable: Hashable, Sendable, Codable, ExpressibleByStringLiteral {
        case mergeable, conflicting, unknown
        case other(String)

        init(_ raw: String?) {
            switch raw?.uppercased() {
            case "MERGEABLE": self = .mergeable
            case "CONFLICTING": self = .conflicting
            case "UNKNOWN", nil, "": self = .unknown
            case let word?: self = .other(word)
            }
        }
        init(stringLiteral value: String) { self.init(value) }
        init(from decoder: Decoder) throws {
            self.init((try? decoder.singleValueContainer()).flatMap { try? $0.decode(String.self) })
        }
        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            try c.encode(rawValue)
        }

        var rawValue: String {
            switch self {
            case .mergeable: "MERGEABLE"
            case .conflicting: "CONFLICTING"
            case .unknown: "UNKNOWN"
            case .other(let word): word
            }
        }
    }

    let repository: String      // owner/name
    let number: Int
    let title: String
    let url: URL
    /// Its author's login; "ghost" when the account was deleted.
    let author: String
    let branch: String
    let isDraft: Bool
    let updatedAt: Date
    let checks: Checks
    let review: Review
    let hasConflicts: Bool
    /// The branch it merges into.
    var base: String = ""
    var mergeState: MergeState = .unknown
    var mergeable: Mergeable = .unknown
    /// The head lives in another repository, or its fork was deleted:
    /// nothing here can push to it.
    var fromFork: Bool = false
    /// The checks on the head commit the poll read, in GitHub's order.
    var checkList: [GitHubCheck] = []
    /// How many checks the head commit has (GitHub's `totalCount`); nil when
    /// not read. More than `checkList` holds when the list was cut short.
    var checkTotal: Int? = nil
    /// Review threads nobody has resolved yet, of those read.
    var unresolvedThreads: Int = 0
    /// Every review thread was read; false when there were more than a page.
    var threadsComplete: Bool = true
    /// When it was opened; distantPast when not read.
    var createdAt: Date = .distantPast
    /// When your review (or your team's) was last asked for; nil when not read.
    var reviewRequestedAt: Date? = nil
    /// What the Luna machine decided about it: its group, why each action is off, its checkout and its task.
    var machine: MachinePullFacts? = nil

    var id: String { "\(repository)#\(number)" }
    /// "luna#10": the repository without its owner, for tight rows.
    var shortName: String { "\(repository.split(separator: "/").last.map(String.init) ?? repository)#\(number)" }

    /// Every check on the head commit is in `checkList`.
    var checksComplete: Bool { (checkTotal ?? 0) <= checkList.count }

    /// A thread is unresolved, or may be: the threads were cut short, and
    /// the ones not read could be open. Either keeps it out of Ready to merge.
    var threadsMayBeOpen: Bool { unresolvedThreads > 0 || !threadsComplete }

    /// Git's Ready to merge, the one rule every surface uses (the notch, the
    /// buddy, the board, the chat): nothing red, no change asked for, no
    /// thread open, and GitHub says the button works (`mergeStateAllows`).
    var isReadyToMerge: Bool { isReadyToMerge(checks: GitChecks.of(self)) }

    func isReadyToMerge(checks: GitChecks) -> Bool {
        if checks.state == .failure || review == .changesRequested || threadsMayBeOpen { return false }
        return mergeStateAllows(checks: checks)
    }

    /// The machine's `readyToMerge`: GitHub's merge state decides. CLEAN and
    /// HAS_HOOKS are ready, UNSTABLE (a check that is not required is red) is
    /// ready unless something still runs. Only while GitHub has not said
    /// (UNKNOWN, as in a pull request built without it) does its stand-in
    /// rule decide: approved or no decision, green or no checks, mergeable,
    /// not a draft, nothing left to resolve.
    func mergeStateAllows(checks: GitChecks) -> Bool {
        if isDraft { return false }
        switch mergeState {
        case .clean, .hasHooks: return true
        case .unstable: return checks.state != .pending
        case .unknown: break
        default: return false
        }
        return (review == .approved || review == .none)
            && (checks.state == .success || checks.state == .none)
            && mergeable == .mergeable && !threadsMayBeOpen
    }
}

/// What the Luna machine decided about a pull request: Luna draws it and
/// decides none of it. Plain values, so every build reads it.
struct MachinePullFacts: Equatable, Sendable {
    /// The machine's task on a PR: Fix CI, Review or Answer threads.
    struct Job: Equatable, Sendable {
        let id: String
        /// The machine's state word: `ci_watch`, `reviewing`, `awaiting_ship`, `pr_watch`…
        let state: String
        let action: GitAction
        /// Only watching the PR (`pr_watch`): it runs nothing and blocks nothing.
        var isWatching: Bool { state == "pr_watch" }
        /// A stage runs, or waits in the queue for its turn (the state is the stage's either way):
        /// the machine's running states. Only then is it an agent at work on the PR.
        var isWorking: Bool { Self.running.contains(state) }
        /// Needs you: at a gate, escalated (stopped or failed), paused on a usage limit, or not started.
        var waits: Bool { state.hasPrefix("awaiting_") || ["reviewing_memory", "escalated", "paused_rate_limit", "draft"].contains(state) }
        private static let running: Set<String> = ["setup", "triage", "test_design", "implementing", "verifying", "e2e",
                                                   "delivering", "ci_watch", "evidence", "shipping", "reviewing", "addressing"]
    }

    /// Its group; nil when the machine named one this Luna doesn't know.
    var split: GitSplit?
    /// Why each action is off, in the machine's words; an action not here can run.
    var blockers: [GitAction: String] = [:]
    /// Off only for want of a checkout: a clone is all it needs.
    var needsClone: Set<GitAction> = []
    /// The checkout the machine acts in; nil until it clones one.
    var checkout: URL?
    var job: Job?
    /// The machine is cloning its repository now.
    var cloning = false
    /// The account it is read and acted on as.
    var account = Account.unsaid
    /// That account opened it; nil from one that doesn't say.
    var mine: Bool?
    /// The head it was read at.
    var head: String?
    /// The last review you left on it; nil when none, or from a machine that doesn't say.
    var myReview: MyReviewFacts?
    /// New commits landed after that review.
    var updatedSinceMyReview = false

    /// The machine's account by its id; none chosen, where several see it; or a machine that doesn't say.
    enum Account: Equatable, Sendable { case unsaid, notChosen, id(String) }
}

/// The review you left on a pull request.
struct MyReviewFacts: Equatable, Sendable {
    enum Verdict: Equatable, Sendable { case approved, changesRequested, commented, dismissed, unknown }
    let verdict: Verdict
    /// When it was submitted; nil when the machine's time can't be read.
    let at: Date?
}

/// Who a write on a pull request goes to GitHub as.
enum MachineWriter: Equatable, Sendable {
    /// The machine's one sign-in, or one GitHub hasn't named yet.
    case unsaid
    case login(String)
    /// None is chosen, so it isn't sent: why. Never as another account.
    case refused(String)

    var login: String? { if case .login(let login) = self { login } else { nil } }
    var refusal: String? { if case .refused(let why) = self { why } else { nil } }
    var isRefused: Bool { refusal != nil }
}

/// One of the machine's GitHub accounts, as Luna says it.
struct MachineReader: Equatable, Identifiable, Sendable {
    let id: String
    let login: String?
    let error: String?
    /// When it was last read; nil when it never was.
    let readAt: Date?
    /// Its pull requests in the inbox, and how many of them ask its review.
    var pulls = 0
    var reviews = 0

    var name: String { login ?? "An account GitHub hasn't named" }
}

/// One check on a pull request's head commit: a CheckRun or a commit
/// status, read the way luna reads it.
struct GitHubCheck: Identifiable, Equatable, Sendable {
    enum Verdict: Equatable, Sendable { case passed, failed, pending }

    let name: String
    /// GitHub's own word for it: the run's conclusion (or status while it
    /// runs), or the status context's state.
    let state: String
    let verdict: Verdict
    let url: URL?
    var id: String { name }

    /// Passed without running: skipped or neutral.
    var skipped: Bool { verdict == .passed && ["SKIPPED", "NEUTRAL"].contains(state.uppercased()) }

    /// Conclusions that mean the run failed. Anything else that completed
    /// (success, skipped, neutral) passed.
    static let runFailed: Set<String> = ["FAILURE", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE", "STALE"]

    /// A CheckRun: pending until it completes, then failed or passed by its conclusion.
    static func run(name: String, status: String, conclusion: String?, url: URL?) -> GitHubCheck {
        let verdict: Verdict = status.uppercased() != "COMPLETED" ? .pending
            : runFailed.contains((conclusion ?? "").uppercased()) ? .failed : .passed
        return GitHubCheck(name: name, state: conclusion ?? status, verdict: verdict, url: url)
    }

    /// A StatusContext: SUCCESS passed, FAILURE or ERROR failed, the rest pending.
    static func status(context: String, state: String, url: URL?) -> GitHubCheck {
        let s = state.uppercased()
        let verdict: Verdict = s == "SUCCESS" ? .passed : (s == "FAILURE" || s == "ERROR") ? .failed : .pending
        return GitHubCheck(name: context, state: state, verdict: verdict, url: url)
    }

    /// The one reader of a `statusCheckRollup.contexts` node, as GraphQL or
    /// `gh … --json statusCheckRollup` gives it: the poll, the PR tab and the
    /// board all read checks here. Without a `__typename` (gh's older
    /// output), a node with a state and no conclusion is a status; a run with
    /// a conclusion and no status completed.
    static func parse(_ node: [String: Any]) -> GitHubCheck? {
        let type = node["__typename"] as? String
        let conclusion = node["conclusion"] as? String
        if type == "StatusContext" || (type == nil && node["state"] is String && conclusion == nil && node["status"] == nil) {
            return .status(context: node["context"] as? String ?? node["name"] as? String ?? "",
                           state: node["state"] as? String ?? "PENDING",
                           url: (node["targetUrl"] as? String).flatMap(URL.init(string:)))
        }
        guard type == nil || type == "CheckRun" else { return nil }
        return .run(name: node["name"] as? String ?? "", status: node["status"] as? String ?? (conclusion == nil ? "" : "COMPLETED"),
                    conclusion: conclusion, url: (node["detailsUrl"] as? String).flatMap(URL.init(string:)))
    }
}

/// Rolled-up checks of a pull request's head commit.
struct GitChecks: Equatable, Sendable {
    enum State: Equatable, Sendable { case success, failure, pending, none }

    let state: State
    /// Of the checks read.
    let passed: Int
    /// Every check on the commit, read or not.
    let total: Int
    /// The red ones among those read.
    let failed: [GitHubCheck]
    let all: [GitHubCheck]
    /// Every check was read; when false, the rollup's word stands in for the rest.
    var complete: Bool = true

    /// The machine's `summarizeChecks`: any red is failure, else any still
    /// running is pending; `none` when there are no checks at all.
    nonisolated static func summarize(_ checks: [GitHubCheck]) -> GitChecks {
        let failed = checks.filter { $0.verdict == .failed }
        let pending = checks.filter { $0.verdict == .pending }.count
        let state: State = checks.isEmpty ? .none : !failed.isEmpty ? .failure : pending > 0 ? .pending : .success
        return GitChecks(state: state, passed: checks.filter { $0.verdict == .passed }.count,
                         total: checks.count, failed: failed, all: checks)
    }

    /// A pull request's checks: its list when the poll read one, else the
    /// rollup's word alone. A list cut short is not the whole story: the
    /// rollup covers every check, so its red or running wins over a passing
    /// tally, and the total is GitHub's.
    nonisolated static func of(_ pr: GitHubPullRequest) -> GitChecks {
        let rollup: State = switch pr.checks {
        case .passing: .success
        case .failing: .failure
        case .running: .pending
        case .none: .none
        }
        if pr.checkList.isEmpty, pr.checksComplete { return GitChecks(state: rollup, passed: 0, total: 0, failed: [], all: []) }
        let read = summarize(pr.checkList)
        guard !pr.checksComplete else { return read }
        let state: State = read.state == .failure || rollup == .failure ? .failure
            : read.state == .pending || rollup == .pending ? .pending
            : rollup == .none ? read.state : .success
        return GitChecks(state: state, passed: read.passed, total: pr.checkTotal ?? read.total,
                         failed: read.failed, all: read.all, complete: false)
    }
}

/// A GitHub login as Luna writes it.
enum GitHubLogin {
    /// The machine's word for an account that was deleted.
    nonisolated static let ghost = "ghost"

    /// The login, or "ghost" when GitHub sent none.
    nonisolated static func author(_ login: String?) -> String {
        let l = login?.trimmingCharacters(in: .whitespaces) ?? ""
        return l.isEmpty ? ghost : l
    }

    /// Two letters for an avatar: "MK" for mkato, "JR" for j-rocha,
    /// "HA" for HigorAlves (a capital inside a login starts a word).
    nonisolated static func initials(_ login: String) -> String {
        let letters = Array(login)
        if letters.count > 1, !login.contains(where: { !$0.isLetter && !$0.isNumber }),
           let i = letters.indices.dropFirst().first(where: { letters[$0].isUppercase }) {
            return (String(letters[0]) + String(letters[i])).uppercased()
        }
        let words = login.split { !$0.isLetter && !$0.isNumber }
        let first = words.count >= 2 ? words.prefix(2).compactMap(\.first) : Array(login.filter { $0.isLetter || $0.isNumber }.prefix(2))
        return String(first).uppercased()
    }
}

/// How many of a search's matches the poll listed: a search reads one page.
struct GitListed: Equatable, Sendable {
    let listed: Int
    let total: Int
    var isWhole: Bool { listed >= total }
    /// "100 of 125" when the page was cut short; nil when it holds them all.
    var label: String? { isWhole ? nil : "\(listed) of \(total)" }
}

/// Everything the machine's poll learns about the user's GitHub day.
struct GitHubSnapshot: Equatable, Sendable {
    let login: String
    /// The user's own open PRs, most recently updated first (one page).
    let myPullRequests: [GitHubPullRequest]
    /// Every match, listed or not (the search's `issueCount`).
    let myPullRequestCount: Int
    /// Open PRs waiting on the user's review (one page).
    let reviewRequests: [GitHubPullRequest]
    let reviewRequestCount: Int
    /// Every account's login, the first account's first; empty for one read alone.
    var logins: [String] = []

    /// Opened by one of your accounts.
    func isMine(_ author: String) -> Bool {
        (logins.isEmpty ? [login] : logins).contains { $0.caseInsensitiveCompare(author) == .orderedSame }
    }

    var mineListed: GitListed { GitListed(listed: myPullRequests.count, total: myPullRequestCount) }
    var reviewsListed: GitListed { GitListed(listed: reviewRequests.count, total: reviewRequestCount) }

    var failing: [GitHubPullRequest] { myPullRequests.filter { GitChecks.of($0).state == .failure } }
    var readyToMerge: [GitHubPullRequest] { myPullRequests.filter(\.isReadyToMerge) }
}
