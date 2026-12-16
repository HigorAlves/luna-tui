import Foundation

// The machine's GitHub shapes, as `GET /openapi.json` says them (luna-tui
// packages/contracts/src/github.ts). Field names are the wire's.

/// Where a PR sits for you; the machine decides it.
public enum PrSplit: String, LenientEnum {
    case reviewRequested = "review_requested", readyToMerge = "ready_to_merge", ciFailed = "ci_failed",
         ciRunning = "ci_running", changesRequested = "changes_requested", mine, unknown
}

public enum ChecksState: String, LenientEnum { case none, pending, success, failure, unknown }

/// The PR tasks the machine runs.
public enum PrTaskRoute: String, LenientEnum { case ciFix = "ci_fix", review, address, unknown }

/// A PR menu's actions, in the menu's order.
public enum PrMenuAction: String, LenientEnum { case ciFix = "ci_fix", address, review, merge, close, unknown }

public struct PrCheck: Codable, Equatable, Sendable {
    public let name: String
    public let state: String
    public let url: String?
}

public struct PrChecks: Codable, Equatable, Sendable {
    public let state: ChecksState
    public let passed: Int
    public let total: Int
    public let failed: [PrCheck]
    public let all: [PrCheck]
}

/// The machine's task on a PR; `pr_watch` only watches it and blocks nothing.
public struct PrTaskRef: Codable, Equatable, Sendable {
    public let id: String
    public let state: String
    public let route: PrTaskRoute

    public var isWatching: Bool { state == "pr_watch" }
}

/// One action on one PR, greyed with the machine's reason.
public struct PrActionState: Codable, Equatable, Sendable {
    public let action: PrMenuAction
    public let allowed: Bool
    public let reason: String?
    public let needsClone: Bool
}

/// The last review you left on a PR.
public struct MyReview: Codable, Equatable, Sendable {
    public enum State: String, LenientEnum { case approved = "APPROVED", changesRequested = "CHANGES_REQUESTED", commented = "COMMENTED", dismissed = "DISMISSED", unknown }
    public let state: State
    /// ISO time.
    public let submittedAt: String

    public init(state: State, submittedAt: String) {
        self.state = state
        self.submittedAt = submittedAt
    }
}

/// One open PR involving you, as the machine polls it.
public struct MachinePullRequest: Codable, Equatable, Sendable, Identifiable {
    public let repo: String
    public let number: Int
    public let title: String
    public let url: String
    public let author: String
    public let mine: Bool
    public let reviewRequested: Bool
    public let isDraft: Bool
    public let headRef: String
    public let baseRef: String
    public let fromFork: Bool
    public let reviewDecision: String?
    public let mergeable: String
    public let mergeState: String
    public let checks: PrChecks
    public let unresolvedThreads: Int
    public let split: PrSplit
    public let localPath: String?
    public let task: PrTaskRef?
    public let updatedAt: String
    /// Absent from a machine older than these fields.
    public let createdAt: String?
    public let reviewRequestedAt: String?
    public let threadsComplete: Bool?
    public let actions: [PrActionState]?
    public let headSha: String?
    public let body: String?
    /// Absent from a machine older than these two; `updatedSinceMyReview` nil reads as false.
    public let myReview: MyReview?
    /// New commits landed after your review.
    public let updatedSinceMyReview: Bool?
    /// `mine` and `reviewRequested` are this account's.
    public let account: PrAccountRef

    /// "owner/name#42", the same id Luna's poll gives a PR.
    public var id: String { "\(repo)#\(number)" }

    public func action(_ which: PrMenuAction) -> PrActionState? { actions?.first { $0.action == which } }
}

/// One `git clone` the machine runs or ran lately.
public struct CloneStatus: Codable, Equatable, Sendable {
    public enum State: String, LenientEnum { case cloning, done, failed, unknown }
    public let repo: String
    public let dest: String
    public let state: State
    public let startedAt: String
    public let finishedAt: String?
    public let error: String?
}

/// `GET /github/prs` (the inbox) and `GET /github/prs/all` (every repo you reach).
public struct PrSnapshot: Codable, Equatable, Sendable {
    public let prs: [MachinePullRequest]
    public let polledAt: String?
    public let error: String?
    public let clones: [CloneStatus]?
    /// One line of what waits on you; the inbox only.
    public let digest: String?
    /// How each account's last read went; absent from an older machine. `error` is the poll's as a whole.
    public let accounts: [GitHubAccountState]?

    public init(prs: [MachinePullRequest], polledAt: String?, error: String?, clones: [CloneStatus]? = nil, digest: String? = nil,
                accounts: [GitHubAccountState]? = nil) {
        self.prs = prs
        self.polledAt = polledAt
        self.error = error
        self.clones = clones
        self.digest = digest
        self.accounts = accounts
    }
}

/// What changed in the inbox between two polls, for Luna to say when it may.
public struct PrActivity: Codable, Equatable, Sendable {
    public enum Kind: String, LenientEnum {
        case reviewRequested = "review_requested", checksFailed = "checks_failed", checksPassed = "checks_passed",
             readyToMerge = "ready_to_merge", changesRequested = "changes_requested", unknown
    }
    public let kind: Kind
    public let repo: String
    public let number: Int
    public let title: String
    public let url: String
    public let at: String

    public init(kind: Kind, repo: String, number: Int, title: String, url: String, at: String) {
        self.kind = kind
        self.repo = repo
        self.number = number
        self.title = title
        self.url = url
        self.at = at
    }
}

/// `GET /github/prs/{owner}/{name}/{number}`: one PR read now.
public struct PrDetail: Codable, Equatable, Sendable {
    public enum State: String, LenientEnum { case open, closed, merged, unknown }
    public struct Thread: Codable, Equatable, Sendable {
        public struct Comment: Codable, Equatable, Sendable {
            public let author: String
            public let body: String
            public let at: String
        }
        public let id: String
        public let path: String?
        public let line: Int?
        public let resolved: Bool
        public let outdated: Bool
        public let comments: [Comment]
    }
    public struct Review: Codable, Equatable, Sendable {
        public let author: String?
        public let state: String
        public let at: String
    }
    public struct File: Codable, Equatable, Sendable {
        public let path: String
        public let additions: Int
        public let deletions: Int
        public let previousPath: String?
    }
    /// The facts: a PR without the inbox's split, checkout, task and menu.
    public struct Facts: Codable, Equatable, Sendable {
        public let repo: String
        public let number: Int
        public let title: String
        public let url: String
        public let author: String
        public let isDraft: Bool
        public let headRef: String
        public let baseRef: String
        /// You authored it, and your review is requested; absent from a machine that doesn't say.
        public let mine: Bool?
        public let reviewRequested: Bool?
        public let reviewDecision: String?
        public let mergeable: String
        public let mergeState: String
        public let checks: PrChecks
        public let unresolvedThreads: Int
        public let fromFork: Bool?
        public let headSha: String?
        /// Absent from a machine that doesn't say.
        public let createdAt: String?
        public let body: String?
        public let account: PrAccountRef
    }
    public let repo: String
    public let number: Int
    public let state: State
    public let facts: Facts
    public let threads: [Thread]
    public let reviews: [Review]
    public let files: [File]
}

/// A PR by its link.
public struct PrLink: Codable, Equatable, Sendable {
    public let url: String
    public let number: Int
    public let isDraft: Bool
}

/// One PR or issue a search found.
public struct IssueHit: Codable, Equatable, Sendable {
    public let number: Int
    public let title: String
    public let url: String
    public let state: String
    public let author: String?
}

public enum IssueKind: String, Sendable { case pr, issue }

/// `GET /health`, the part Luna reads.
public struct MachineHealth: Codable, Equatable, Sendable {
    public let ok: Bool
    public let problems: [String]?
    /// The repositories folder the machine sees: a clone or push outside it is refused.
    public let reposDir: String?
    /// The machine's version; nil from one that doesn't say.
    public let version: String?
    /// Which database it runs on: another one is another machine. Nil from one that doesn't say.
    public let instanceId: String?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decode(Bool.self, forKey: .ok)
        problems = try? c.decodeIfPresent([String].self, forKey: .problems)
        reposDir = try? c.decodeIfPresent(String.self, forKey: .reposDir)
        version = try? c.decodeIfPresent(String.self, forKey: .version)
        instanceId = c.lenient(.instanceId)
    }
}
