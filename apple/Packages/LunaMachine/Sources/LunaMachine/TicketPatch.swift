import Foundation

/// The part of a ticket a person writes.
public struct TicketText: Equatable, Sendable {
    public var title: String
    public var description: String
    public var criteria: [String]
    /// A folder's path, the old way to name it; `repo` is "github.com/acme/app".
    public var repoPath: String?
    public var repo: String?

    public init(title: String, description: String, criteria: [String], repoPath: String? = nil, repo: String? = nil) {
        self.title = title
        self.description = description
        self.criteria = criteria
        self.repoPath = repoPath
        self.repo = repo
    }
}

/// An edit of a ticket as `PATCH /tasks/{id}` takes it: only the fields that changed, only fields a
/// person owns. What the machine owns (its state, seq, spend…) is refused, and so is a field this
/// build doesn't know: neither is ever sent. Pure.
public struct TicketPatch: Equatable, Sendable {
    /// What a person may edit. A new one is added here when the machine takes it.
    public enum Field: String, CaseIterable, Sendable { case title, description, criteria, repo, repoPath }

    /// Whose a field of a ticket is.
    public enum Owner: Equatable, Sendable {
        case person, machine, unknown

        public init(of name: String) {
            self = Field(rawValue: name) != nil ? .person : TicketPatch.machineOwned.contains(name) ? .machine : .unknown
        }
    }

    /// Why a patch can't be made, by field name; names only, never values.
    public struct Refused: Error, Equatable, Sendable {
        public let machineOwned: [String]
        public let unknown: [String]
        public let wrongShape: [String]

        public init(machineOwned: [String] = [], unknown: [String] = [], wrongShape: [String] = []) {
            self.machineOwned = machineOwned
            self.unknown = unknown
            self.wrongShape = wrongShape
        }
    }

    public let changes: [Field: WireValue]
    /// The ticket's seq the edit was made on.
    public let base: Int?

    /// What changed between two readings of a ticket's text.
    public init(from before: TicketText, to after: TicketText, base: Int?) {
        let was = Self.values(before)
        changes = Self.values(after).filter { was[$0.key] != $0.value }
        self.base = base
    }

    /// Fields named by someone else (a session, a form): all a person's and well shaped, or none.
    public init(fields: [String: WireValue], base: Int? = nil) throws {
        let named = { (owner: Owner) in fields.keys.filter { Owner(of: $0) == owner }.sorted() }
        let mine = Dictionary(uniqueKeysWithValues: fields.compactMap { name, value in Field(rawValue: name).map { ($0, value) } })
        let wrong = mine.filter { !Self.fits($0.value, $0.key) }.map(\.key.rawValue).sorted()
        let refused = Refused(machineOwned: named(.machine), unknown: named(.unknown), wrongShape: wrong)
        guard refused == Refused() else { throw refused }
        changes = mine
        self.base = base
    }

    public var isEmpty: Bool { changes.isEmpty }

    /// The request's body.
    public func body() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(Dictionary(uniqueKeysWithValues: changes.map { ($0.key.rawValue, $0.value) }))
    }

    /// The edit on top of a ticket's text, for a `Mirror`'s intent.
    public func apply(to text: inout TicketText) {
        for (field, value) in changes {
            switch (field, value) {
            case (.title, .string(let s)): text.title = s
            case (.description, .string(let s)): text.description = s
            case (.criteria, .array(let list)): text.criteria = list.compactMap { if case .string(let s) = $0 { s } else { nil } }
            case (.repoPath, .string(let s)): text.repoPath = s
            case (.repoPath, .null): text.repoPath = nil
            case (.repo, .string(let s)): text.repo = s
            case (.repo, .null): text.repo = nil
            default: break
            }
        }
    }

    private static func values(_ text: TicketText) -> [Field: WireValue] {
        [.title: .string(text.title), .description: .string(text.description),
         .criteria: .array(text.criteria.map(WireValue.string)), .repoPath: text.repoPath.map(WireValue.string) ?? .null, .repo: text.repo.map(WireValue.string) ?? .null]
    }

    private static func fits(_ value: WireValue, _ field: Field) -> Bool {
        switch (field, value) {
        case (.title, .string), (.description, .string), (.repoPath, .string), (.repoPath, .null), (.repo, .string), (.repo, .null): true
        case (.criteria, .array(let list)): list.allSatisfy { if case .string = $0 { true } else { false } }
        default: false
        }
    }

    /// The machine's own fields on a ticket (luna-tui `packages/contracts`, `Task`), and the ones its
    /// contract is adding. `source` is set once, when the ticket is made.
    static let machineOwned: Set<String> = [
        "id", "number", "source", "route", "branch", "worktreePath", "state", "column", "waitingOnYou", "running", "queued",
        "retries", "resumeTo", "reason", "archiveReason", "spentUsd", "workedMs", "diff", "tests", "jira", "sla", "stages",
        "classification", "record", "evidence", "seq", "lastRun", "gate", "createdAt", "updatedAt", "execution", "session",
        "actions", "moves", "ship", "reports", "buildProgress",
    ]
}
