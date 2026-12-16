import Foundation

// GitHub with several accounts, and what a PR gains (contract: "GitHub with several accounts"): its
// paths, calls and wire types. A route with `{owner}/{name}` takes `?host=`, github.com by default, the
// only host there is, so none is sent.

extension MachineClient {
    public enum GitHubPaths {
        public static let accounts = MachinePath("github", "accounts")
        public static func ownerAccount(host: String, owner: String) -> MachinePath { MachinePath("github", "accounts", "owners", host, owner) }
        public static func repoAccount(host: String, owner: String, name: String) -> MachinePath { MachinePath("github", "accounts", "repos", host, owner, name) }
        /// `repo` as a PR has it: "owner/name".
        public static func pull(_ repo: String, _ number: Int) -> MachinePath { MachinePath("github", "prs").appending(repo: repo).appending(String(number)) }
        public static func comments(_ repo: String, _ number: Int) -> MachinePath { pull(repo, number).appending("comments") }
        public static func replies(_ repo: String, _ number: Int, thread: String) -> MachinePath { pull(repo, number).appending("threads", thread, "replies") }
        public static func resolve(_ repo: String, _ number: Int, thread: String) -> MachinePath { pull(repo, number).appending("threads", thread, "resolve") }
        public static func rerun(_ repo: String, _ number: Int) -> MachinePath { pull(repo, number).appending("checks", "rerun") }
        /// `?path=`.
        public static func patch(_ repo: String, _ number: Int) -> MachinePath { pull(repo, number).appending("files", "patch") }
        public static let open = MachinePath("github", "pr")
        public static let clone = MachinePath("github", "clone")
    }

    // MARK: Accounts

    public func githubAccounts() async throws -> GitHubAccountList { try await send("GET", GitHubPaths.accounts) }

    /// The account an owner's repositories are read and acted on as; nil takes the choice away.
    public func pickAccount(_ account: String?, owner: String) async throws -> GitHubAccountList {
        try await send("PUT", GitHubPaths.ownerAccount(host: GitHubAccountList.host, owner: owner), body: GitHubAccountPick(account: account), wait: Self.writeTimeout)
    }

    /// The account a repository ("owner/name") is read and acted on as; nil takes the choice away.
    public func pickAccount(_ account: String?, repo: String) async throws -> GitHubAccountList {
        let parts = repo.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { throw MachineError.unsendable }
        return try await send("PUT", GitHubPaths.repoAccount(host: GitHubAccountList.host, owner: parts[0], name: parts[1]),
                              body: GitHubAccountPick(account: account), wait: Self.writeTimeout)
    }

    // MARK: A person's writes on a PR, each as its repository's account or refused (409 `no_account`)

    public func comment(repo: String, number: Int, body: String, key: String) async throws -> GitHubPosted {
        try await send("POST", GitHubPaths.comments(repo, number), body: GitHubBody(body), .key(key), accept: [201], wait: Self.writeTimeout)
    }

    public func reply(repo: String, number: Int, thread: String, body: String, key: String) async throws -> GitHubPosted {
        try await send("POST", GitHubPaths.replies(repo, number, thread: thread), body: GitHubBody(body), .key(key), accept: [201], wait: Self.writeTimeout)
    }

    public func resolve(repo: String, number: Int, thread: String) async throws {
        try await perform("POST", GitHubPaths.resolve(repo, number, thread: thread), body: GitHubResolve(), wait: Self.writeTimeout)
    }

    /// Runs the failed jobs of these workflow runs again, or of every run that failed; the runs started again.
    public func rerunChecks(repo: String, number: Int, runs: [String]? = nil, key: String) async throws -> [String] {
        let answer: GitHubRerunAnswer = try await send("POST", GitHubPaths.rerun(repo, number), body: GitHubRerun(runIds: runs), .key(key), accept: [202], wait: Self.writeTimeout)
        return answer.rerun.map(\.text)
    }

    /// One file's change, read now.
    public func patch(repo: String, number: Int, path: String) async throws -> GitHubFilePatch {
        try await send("GET", GitHubPaths.patch(repo, number), query: ["path": path])
    }

    /// Opens the PR of a branch that is on the host already (or answers the one open); 409 `no_branch` when it isn't there.
    /// `key` names the request across its retries.
    public func openPR(_ request: GitHubOpenPR, key: String? = nil) async throws -> PrLink {
        try await send("POST", GitHubPaths.open, body: request, key.map(RequestConditions.key) ?? .none, accept: [200, 201], wait: Self.writeTimeout)
    }

    /// Clones "host/owner/name" in the background, under the folder the machine sees.
    public func clone(repo: String) async throws {
        try await perform("POST", GitHubPaths.clone, body: GitHubClone(repo: repo))
    }
}

public struct GitHubAccountList: Decodable, Equatable, Sendable {
    public struct Account: Decodable, Equatable, Sendable, Identifiable {
        /// The credential's id.
        public let id: String
        public let host: String
        public let login: String?
        public let polledAt: String?
        public let error: String?

        enum CodingKeys: String, CodingKey { case id, host, login, polledAt, error }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            host = c.lenient(.host) ?? "github.com"
            login = c.lenient(.login)
            polledAt = c.lenient(.polledAt)
            error = c.lenient(.error)
        }
    }
    public let accounts: [Account]
    /// The account of each owner ("host/owner") and repository ("host/owner/name"), in lower case.
    public let owners: [String: String]
    public let repos: [String: String]

    /// The only host the machine works with.
    public static let host = "github.com"

    enum CodingKeys: String, CodingKey { case accounts, owners, repos }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accounts = c.list(.accounts)
        owners = c.lenient(.owners) ?? [:]
        repos = c.lenient(.repos) ?? [:]
    }

    public func account(_ id: String) -> Account? { accounts.first { $0.id == id } }

    /// Several read GitHub: which one is said only then.
    public var isMixed: Bool { accounts.count > 1 }

    /// The account a repository goes to, as the machine routes it.
    public enum Route: Equatable, Sendable {
        case account(String)
        /// None is chosen, and several could be.
        case notChosen
        /// The one chosen isn't connected any more.
        case gone
        case noAccounts

        public var account: String? { if case .account(let id) = self { id } else { nil } }
    }

    /// Its own pick, else its owner's, else the only account. A pick whose account left refuses: it never
    /// falls through to the next rule.
    public func route(_ repo: String) -> Route {
        let parts = repo.lowercased().split(separator: "/", omittingEmptySubsequences: false)
        guard !accounts.isEmpty else { return .noAccounts }
        guard parts.count == 2 else { return .notChosen }
        if let pick = repos["\(Self.host)/\(parts[0])/\(parts[1])"] ?? owners["\(Self.host)/\(parts[0])"] {
            return account(pick) == nil ? .gone : .account(pick)
        }
        return accounts.count == 1 ? .account(accounts[0].id) : .notChosen
    }
}

/// Which account a PR is read as: the credential's id; none chosen while several see it; or a machine
/// that doesn't say (older than accounts).
public enum PrAccountRef: Codable, Equatable, Sendable {
    case unsaid, notChosen, id(String)

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .notChosen } else { self = (try? c.decode(String.self)).map(PrAccountRef.id) ?? .unsaid }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        if case .id(let id) = self { try c.encode(id) } else { try c.encodeNil() }
    }
}

// What the synthesized Codable of a type with a `PrAccountRef` calls: a key that isn't there is `unsaid`.
extension KeyedDecodingContainer {
    func decode(_ type: PrAccountRef.Type, forKey key: Key) throws -> PrAccountRef {
        guard contains(key) else { return .unsaid }
        return (try? decodeNil(forKey: key)) == true ? .notChosen : try PrAccountRef(from: superDecoder(forKey: key))
    }
}
extension KeyedEncodingContainer {
    mutating func encode(_ value: PrAccountRef, forKey key: Key) throws {
        if value != .unsaid { try value.encode(to: superEncoder(forKey: key)) }
    }
}

/// A post's own name (`Idempotency-Key`): the same across its tries while its words are, so a retry never
/// posts twice. One the machine can't tell the end of is sent again only when a person says so.
public struct SendKey: Sendable {
    private let make: @Sendable () -> String
    private var key: String?
    private var words: String?
    /// It may have been posted: the machine has no answer recorded for it.
    public private(set) var mayBeThere = false

    public init(_ make: @escaping @Sendable () -> String = { UUID().uuidString }) { self.make = make }

    /// The key to send these words under.
    public mutating func key(for words: String) -> String {
        if words != self.words { sent() }
        self.words = words
        let key = key ?? make()
        self.key = key
        return key
    }

    /// Whether it may be there already (409 `idempotency_pending`).
    @discardableResult
    public mutating func failed(_ error: MachineError) -> Bool {
        guard error.refusal == .idempotencyPending else { return false }
        mayBeThere = true
        return true
    }

    /// Posted: the same words again are another.
    public mutating func sent() { (key, words, mayBeThere) = (nil, nil, false) }

    /// A person looked, and says to send it anyway.
    public mutating func again() { (key, mayBeThere) = (nil, false) }
}

/// The account an owner or a repository is read and acted on as; nil takes the pick away, so it is sent as null.
public struct GitHubAccountPick: Encodable, Equatable, Sendable {
    public let account: String?
    public init(account: String?) { self.account = account }
    private enum CodingKeys: String, CodingKey { case account }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(account, forKey: .account)
    }
}

/// `PrSnapshot`'s `accounts`: one that fails doesn't blank the others.
public struct GitHubAccountState: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let error: String?
    public let polledAt: String?

    enum CodingKeys: String, CodingKey { case id, error, polledAt }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        error = c.lenient(.error)
        polledAt = c.lenient(.polledAt)
    }
}

/// A comment's or a thread reply's body.
public struct GitHubBody: Encodable, Equatable, Sendable {
    public let body: String
    public init(_ body: String) { self.body = body }
}

/// What was posted, and where.
public struct GitHubPosted: Decodable, Equatable, Sendable {
    public let id: WireID
    public let url: String
}

public struct GitHubResolve: Encodable, Equatable, Sendable {
    public let resolved: Bool
    public init(resolved: Bool = true) { self.resolved = resolved }
}

/// Which failed runs to run again; nil is all of them.
public struct GitHubRerun: Encodable, Equatable, Sendable {
    /// Text, though GitHub's are numbers: the machine takes nothing else.
    public let runIds: [String]?
    public init(runIds: [String]? = nil) { self.runIds = runIds }
}

public struct GitHubRerunAnswer: Decodable, Equatable, Sendable { public let rerun: [WireID] }

public struct GitHubFilePatch: Decodable, Equatable, Sendable {
    public let path: String
    public let previousPath: String?
    public let patch: String?
    /// Cut short by GitHub or the machine: what is shown isn't the whole.
    public let truncated: Bool

    enum CodingKeys: String, CodingKey { case path, previousPath, patch, truncated }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        previousPath = c.lenient(.previousPath)
        patch = c.lenient(.patch)
        truncated = c.lenient(.truncated) ?? false
    }
}

/// `POST /github/pr`, the new form: opens a PR for a branch that is already on the host, and pushes nothing.
public struct GitHubOpenPR: Encodable, Equatable, Sendable {
    /// "host/owner/name".
    public let repo: String
    public let branch: String
    public let title: String
    public var body: String?
    public var base: String?
    public var draft: Bool?
    public init(repo: String, branch: String, title: String, body: String? = nil, base: String? = nil, draft: Bool? = nil) {
        (self.repo, self.branch, self.title, self.body, self.base, self.draft) = (repo, branch, title, body, base, draft)
    }
}

/// `POST /github/clone`, the new form: under the folder the machine sees, by the repository's name.
public struct GitHubClone: Encodable, Equatable, Sendable {
    public let repo: String
    public init(repo: String) { self.repo = repo }
}
