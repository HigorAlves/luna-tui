import Foundation

// The inbox, the digest and the notices (contract: "Inbox, digest and notices"; the bodies are hb-inbox's).

extension MachineClient {
    public enum InboxPaths {
        /// `?split=`.
        public static let inbox = MachinePath("inbox")
        public static func item(_ key: String) -> MachinePath { MachinePath("inbox", key) }
        public static let approveAll = MachinePath("inbox", "approve-all")
        /// `?since=`.
        public static let digest = MachinePath("digest")
        public static let digestSeen = MachinePath("digest", "seen")
        /// `?since=&after=`.
        public static let notices = MachinePath("notices")
        public static let noticesSeen = MachinePath("notices", "seen")
    }

    public func inbox() async throws -> MachineInbox { try await send("GET", InboxPaths.inbox) }

    /// Made on the item's `rev`; 409 `stale_rev` carries it as it is.
    public func markInbox(_ key: String, rev: Int, _ mark: InboxMark) async throws -> MachineInbox.Item {
        try await send("PATCH", InboxPaths.item(key), body: mark.body, .ifMatch(rev), wait: Self.writeTimeout)
    }

    /// Each gate in turn, as it was shown. One that isn't approved says why.
    public func approveAll(_ gates: InboxApproveAll) async throws -> InboxApproved {
        try await send("POST", InboxPaths.approveAll, body: gates, wait: Self.writeTimeout)
    }

    /// Since it was last marked seen.
    public func digest() async throws -> MachineDigest { try await send("GET", InboxPaths.digest) }
    public func digestSeen(_ seen: DigestSeen) async throws { try await perform("POST", InboxPaths.digestSeen, body: seen, wait: Self.writeTimeout) }

    /// What was made after the last one heard; everything kept when none was.
    public func notices(after cursor: NoticeLedger.Cursor?) async throws -> MachineList<MachineNotice> {
        try await send("GET", InboxPaths.notices, query: cursor.map { ["since": $0.at, "after": $0.id] } ?? [:])
    }
    public func noticesSeen(_ seen: NoticesSeen) async throws { try await perform("POST", InboxPaths.noticesSeen, body: seen, wait: Self.writeTimeout) }
}

public struct MachineInbox: Decodable, Equatable, Sendable {
    /// What a person does about an item, in the order a client shows it.
    public enum Split: String, LenientEnum, CaseIterable { case approve, review, failed, stale, pr, machine, unknown }
    public enum Kind: String, LenientEnum, CaseIterable {
        case ticket, pr, ticketDraft = "ticket_draft", complianceDraft = "compliance_draft", base, budget, jira, mcp, unknown
    }

    public struct Gate: Decodable, Equatable, Sendable {
        /// What a decision names.
        public let id: String
        /// When the machine answers it by itself; nil when a person has to.
        public let autoAt: Date?
        /// Why it doesn't, when it might have.
        public let autoOff: String?
        /// One yes answers it: it may be approved with others.
        public let together: Bool

        enum CodingKeys: String, CodingKey { case id, auto, autoOff, together }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            let auto: WireValue? = c.lenient(.auto)
            autoAt = auto?["held"]?.bool == true ? nil : MachineDate.read(auto?["at"]?.string)
            autoOff = c.lenient(.autoOff)
            together = c.lenient(.together) ?? false
        }
    }

    public struct Item: Decodable, Equatable, Sendable, Identifiable {
        /// Stable while it is the same thing: `task:<id>`, `pr:<owner>/<name>#<n>`.
        public let key: String
        public let kind: Kind
        /// The ticket it is about; nil when it is about none.
        public let taskId: String?
        public let split: Split
        public let title: String
        /// What it waits for, in a few words.
        public var why: String
        public let since: Date?
        public let overdue: Bool
        public let priority: MachinePriority?
        public let gate: Gate?
        public let actions: [MachineAction]
        /// What a mark is made on; 0 before any.
        public var rev: Int
        public var seenAt: Date?
        public var snoozedUntil: Date?
        public var doneAt: Date?
        public var id: String { key }

        public func action(_ id: String) -> MachineAction? { actions.first { $0.id == id } }
        public func isHidden(_ now: Date) -> Bool { doneAt != nil || snoozedUntil.map { $0 > now } ?? false }

        enum CodingKeys: String, CodingKey { case key, kind, taskId, split, title, why, since, overdue, priority, gate, actions, rev, seenAt, snoozedUntil, doneAt }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = try c.decode(String.self, forKey: .key)
            kind = c.lenient(.kind) ?? .unknown
            taskId = c.lenient(.taskId)
            split = c.lenient(.split) ?? .unknown
            title = c.lenient(.title) ?? key
            why = c.lenient(.why) ?? ""
            since = c.date(.since)
            overdue = c.lenient(.overdue) ?? false
            priority = c.lenient(.priority)
            gate = c.lenient(.gate)
            actions = c.list(.actions)
            rev = c.lenient(.rev) ?? 0
            seenAt = c.date(.seenAt)
            snoozedUntil = c.date(.snoozedUntil)
            doneAt = c.date(.doneAt)
        }
    }

    public let items: [Item]
    /// How many couldn't be read: the list isn't whole.
    public let unreadable: Int
    public let counts: [String: Int]
    public let seq: Int?

    public func count(_ split: Split) -> Int { counts[split.rawValue] ?? 0 }

    enum CodingKeys: String, CodingKey { case items, counts, seq }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let list = try c.decode(Lossy<Item>.self, forKey: .items)
        items = list.elements
        unreadable = list.unreadable
        counts = c.lenient(.counts) ?? [:]
        seq = c.lenient(.seq)
    }
}

/// What a person does to an item: `PATCH /inbox/{key}`. It holds for the item as it stands.
public enum InboxMark: Equatable, Sendable {
    case snooze(until: Date), wake, done(Bool), seen

    var body: WireValue {
        switch self {
        case .snooze(let until): ["snoozedUntil": .string(MachineDate.text(until))]
        case .wake: ["snoozedUntil": .null]
        case .done(let done): ["done": .bool(done)]
        case .seen: ["seen": .bool(true)]
        }
    }

    func apply(_ item: inout MachineInbox.Item, now: Date) {
        switch self {
        case .snooze(let until): item.snoozedUntil = until
        case .wake: item.snoozedUntil = nil
        case .done(let done): item.doneAt = done ? now : nil
        case .seen: item.seenAt = now
        }
    }
}

/// `POST /inbox/approve-all`: each gate as it was shown.
public struct InboxApproveAll: Encodable, Equatable, Sendable {
    public struct Gate: Encodable, Equatable, Sendable {
        public let taskId: String
        public let gate: String
        public init(taskId: String, gate: String) { (self.taskId, self.gate) = (taskId, gate) }
    }
    public let split: MachineInbox.Split
    public let gates: [Gate]
    public init(split: MachineInbox.Split, gates: [Gate]) { (self.split, self.gates) = (split, gates) }
}

public struct InboxApproved: Decodable, Equatable, Sendable {
    public struct Result: Decodable, Equatable, Sendable {
        public let taskId: String
        public let ok: Bool
        public let error: String?
        public let message: String?
    }
    public let results: [Result]
}

public struct MachineDigest: Decodable, Equatable, Sendable {
    public enum Name: String, LenientEnum, CaseIterable { case shipped, escalated, needsYou = "needs_you", closed, unknown }
    public struct Group: Decodable, Equatable, Sendable {
        public let group: Name
        public let taskIds: [String]
    }
    public let since: String?
    public let groups: [Group]
    public var sinceAt: Date? { MachineDate.read(since) }

    enum CodingKeys: String, CodingKey { case since, groups }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        since = c.lenient(.since)
        groups = c.list(.groups)
    }
}

/// `POST /digest/seen`.
public struct DigestSeen: Encodable, Equatable, Sendable {
    public let at: String
    public init(at: String) { self.at = at }
}

/// `POST /notices/seen`.
public struct NoticesSeen: Encodable, Equatable, Sendable {
    public let ids: [String]
    public init(ids: [String]) { self.ids = ids }
}

/// Something to say once. It holds ids and a kind, never a title or a text: the sentence is the client's.
public struct MachineNotice: Decodable, Equatable, Sendable, Identifiable {
    public enum Kind: String, LenientEnum, CaseIterable {
        case needsYou = "needs_you", escalated, paused, gateOverdue = "gate_overdue", stageOverdue = "stage_overdue", jiraMoved = "jira_moved", pr, unknown
    }
    public struct Ref: Decodable, Equatable, Sendable {
        public let entity: String
        public let id: String
    }
    public let id: String
    public let kind: Kind
    public let ref: Ref
    public let at: String?
    public let seenAt: String?

    enum CodingKeys: String, CodingKey { case id, kind, ref, at, seenAt }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = c.lenient(.kind) ?? .unknown
        ref = try c.decode(Ref.self, forKey: .ref)
        at = c.lenient(.at)
        seenAt = c.lenient(.seenAt)
    }
}

public enum MachinePriority: String, LenientEnum, CaseIterable, CodingKeyRepresentable {
    case p0 = "P0", p1 = "P1", p2 = "P2", p3 = "P3", unknown
    public static let allCases: [MachinePriority] = [.p0, .p1, .p2, .p3]
}
