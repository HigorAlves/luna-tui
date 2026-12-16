import Foundation

// Slack as the backend says it (hb-slack's `packages/contracts/src/slack.ts`). The text of a message is in
// these values and nowhere else: none of them is ever logged or kept on disk.

/// The backend's times: ISO 8601, with or without a fraction.
public enum MachineDate {
    public static func read(_ text: String?) -> Date? {
        guard let text else { return nil }
        return (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))) ?? (try? Date(text, strategy: .iso8601))
    }
    public static func text(_ date: Date) -> String { date.formatted(.iso8601) }
}

extension KeyedDecodingContainer {
    func date(_ key: Key) -> Date? { MachineDate.read(lenient(String.self, key)) }
}

public enum MachineSlackPriority: String, LenientEnum, CaseIterable, CodingKeyRepresentable {
    case p0 = "P0", p1 = "P1", p2 = "P2", p3 = "P3", unknown
    public static let allCases: [MachineSlackPriority] = [.p0, .p1, .p2, .p3]
}

public struct MachineSlackUser: Decodable, Equatable, Sendable {
    public let id, name: String
    public let isBot: Bool
    enum CodingKeys: String, CodingKey { case id, name, isBot }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = c.lenient(.name) ?? id
        isBot = c.lenient(.isBot) ?? false
    }
}

public struct MachineSlackPlace: Decodable, Equatable, Sendable {
    public enum Kind: String, LenientEnum { case channel, group, dm, mpim, unknown }
    public let id, name: String
    public let kind: Kind
    /// Shared with people outside the workspace; nil from a machine that doesn't say.
    public let external: Bool?
    /// Who is in a group message, "Mika (U1)"; nil from a machine that doesn't say.
    public let members: [String]?
    enum CodingKeys: String, CodingKey { case id, name, kind, external, members }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = c.lenient(.name) ?? id
        kind = c.lenient(.kind) ?? .unknown
        external = c.lenient(.external)
        struct Member: Decodable { let id: String; let name: String? }
        members = c.lenient([Member].self, .members)?.map { "\($0.name ?? $0.id) (\($0.id))" }
    }
}

public struct MachineSlackItem: Decodable, Equatable, Sendable, Identifiable {
    public enum Kind: String, LenientEnum { case mention, dm, threadReply = "thread_reply", reaction, watch, automated, unknown }
    public enum Split: String, LenientEnum { case needsReply = "needs_reply", waitingOnThem = "waiting_on_them", decide, fyi, snoozed, done, unknown }

    public struct Triage: Decodable, Equatable, Sendable {
        public enum Category: String, LenientEnum { case blocker, decision, question, request, fyi, social, automated, complianceRequest = "compliance_request", unknown }
        public enum By: String, LenientEnum { case model, rules, unknown }
        public let priority: MachineSlackPriority
        public let category: Category
        public let expectsReply: Bool
        public let summary, why: String
        public let draft: String?
        public let by: By
        public let overridden: Bool
        enum CodingKeys: String, CodingKey { case priority, category, expectsReply, summary, why, draft, by, overridden }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            priority = try c.decode(MachineSlackPriority.self, forKey: .priority)
            category = c.lenient(.category) ?? .unknown
            expectsReply = c.lenient(.expectsReply) ?? false
            summary = c.lenient(.summary) ?? ""
            why = c.lenient(.why) ?? ""
            draft = c.lenient(.draft)
            by = c.lenient(.by) ?? .unknown
            overridden = c.lenient(.overridden) ?? false
        }
    }

    public struct Context: Decodable, Equatable, Sendable {
        public let ts: String
        public let user: MachineSlackUser
        public let text: String
    }

    /// A draft that waits for a person's tap.
    public struct Draft: Decodable, Equatable, Sendable {
        public let id, text: String
        public let hash: String?
    }

    public let id: String
    /// The team id; nil on a row from before several workspaces.
    public let workspace: String?
    public let kind: Kind
    public let channel: MachineSlackPlace
    public let author: MachineSlackUser
    public let text: String
    public let threadTs: String?
    public let context: [Context]
    public let permalink: String
    /// The latest message's.
    public let ts: Date
    public let matched: [String]
    public let count, replies: Int
    public let youReplied: Bool
    public let doneAt, snoozedUntil, reopenedAt, dueAt: Date?
    public let triage: Triage?
    public let split: Split
    /// The ticket made from it, by the machine's id.
    public let task: String?
    public let draft: Draft?
    /// The author is a VIP, of all workspaces or of this one; nil from a machine that doesn't say.
    public let vip: Bool?
    /// What may be done with it now, and why not; none from a machine that doesn't say.
    public let actions: [MachineSlackAction]
    /// What it may be about, as the machine found, and what it or a person said.
    public let candidates: [Candidate]
    public let relation: Relation?
    /// What the thread is, as the machine or a person said; nil when nobody did.
    public let kindOfThread: String?
    /// The machine isn't sure of the kind and waits for a person.
    public let asksKind: Bool

    enum CodingKeys: String, CodingKey {
        case id, workspace, kind, channel, author, text, threadTs, context, permalink, ts, matched, count, replies, youReplied
        case doneAt, snoozedUntil, reopenedAt, dueAt, triage, split, linked, draft, conversation, vip, actions
    }
    private struct Linked: Decodable { let taskId: String? }
    private struct Conversation: Decodable {
        struct Classification: Decodable { let kind, verdict: String? }
        let classification: Classification?
        let shortlist: [Candidate]
        let relation: Relation?
        enum CodingKeys: String, CodingKey { case classification, shortlist, relation }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            classification = c.lenient(.classification)
            shortlist = c.list(.shortlist)
            relation = c.lenient(.relation)
        }
    }

    /// Something a thread may be about, from the machine's own short list: a person picks one of these and nothing else.
    public struct Candidate: Decodable, Equatable, Sendable, Identifiable {
        public enum Kind: String, LenientEnum { case open, closed, backlog, unknown }
        public let id: String
        public let kind: Kind
        public let title: String?
    }
    public struct Relation: Decodable, Equatable, Sendable {
        public enum Kind: String, LenientEnum {
            case inProgress = "related_to_in_progress", backlog = "related_to_backlog", newCandidate = "new_candidate", none, ask, unknown
        }
        public let type: Kind
        public let target: String?
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        workspace = c.lenient(.workspace)
        kind = c.lenient(.kind) ?? .unknown
        channel = try c.decode(MachineSlackPlace.self, forKey: .channel)
        author = try c.decode(MachineSlackUser.self, forKey: .author)
        text = c.lenient(.text) ?? ""
        threadTs = c.lenient(.threadTs)
        context = c.list(.context)
        permalink = c.lenient(.permalink) ?? ""
        guard let at = c.date(.ts) else { throw DecodingError.dataCorruptedError(forKey: .ts, in: c, debugDescription: "no time") }
        ts = at
        matched = c.lenient(.matched) ?? []
        count = c.lenient(.count) ?? 1
        replies = c.lenient(.replies) ?? 0
        youReplied = c.lenient(.youReplied) ?? false
        doneAt = c.date(.doneAt)
        snoozedUntil = c.date(.snoozedUntil)
        reopenedAt = c.date(.reopenedAt)
        dueAt = c.date(.dueAt)
        triage = c.lenient(.triage)
        split = c.lenient(.split) ?? .unknown
        task = c.lenient(Linked.self, .linked)?.taskId
        draft = c.lenient(.draft)
        vip = c.lenient(.vip)
        actions = c.list(.actions)
        let conversation = c.lenient(Conversation.self, .conversation)
        candidates = conversation?.shortlist ?? []
        relation = conversation?.relation
        let said = conversation?.classification
        kindOfThread = said?.kind
        asksKind = said?.verdict == "ask"
    }
}

/// What may be done with an item, in the machine's words.
public struct MachineSlackAction: Decodable, Equatable, Sendable {
    public enum Name: String, LenientEnum { case reply, nudge, done, reopen, snooze, unsnooze, undo, task, priority, kind, relation, unknown }
    public let id: Name
    public let allowed: Bool
    public let reason: String?
    /// A sentence to show first.
    public let confirm: String?
}

/// A piece of a message: its styles, and at most one link or mention.
public struct MachineSlackRun: Decodable, Equatable, Sendable {
    public enum Style: String, LenientEnum { case bold, italic, strike, code, pre, quote, unknown }
    public let text: String
    public let style: [Style]
    /// http, https or mailto; anything else isn't a link.
    public let link: URL?
    /// Names someone, a group, a channel or everyone.
    public let isMention: Bool
    enum CodingKeys: String, CodingKey { case text, style, link, user, channel, usergroup, broadcast }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        style = c.list(.style)
        link = c.lenient(String.self, .link).flatMap(URL.init(string:)).flatMap { ["http", "https", "mailto"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
        isMention = [CodingKeys.user, .channel, .usergroup, .broadcast].contains { c.lenient(String.self, $0) != nil }
    }
}

public struct MachineSlackWatch: Decodable, Equatable, Sendable, Identifiable {
    public enum Kind: String, LenientEnum { case usergroup, broadcast, keyword, channel, unknown }
    public let id: String
    public let workspace: String?
    public let kind: Kind
    public let value, label: String
    public let channels: [String]
    public let enabled, builtin: Bool
    /// An item it matches is at least this pressing.
    public let priority: MachineSlackPriority?
    enum CodingKeys: String, CodingKey { case id, workspace, kind, value, label, channels, enabled, builtin, priority }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        workspace = c.lenient(.workspace)
        kind = c.lenient(.kind) ?? .unknown
        value = c.lenient(.value) ?? ""
        label = c.lenient(.label) ?? value
        channels = c.lenient(.channels) ?? []
        enabled = c.lenient(.enabled) ?? true
        builtin = c.lenient(.builtin) ?? false
        priority = c.lenient(.priority)
    }
}

/// One workspace's own state: one that fails says so here, and its items stay as last read.
public struct MachineSlackWorkspace: Decodable, Equatable, Sendable, Identifiable {
    public enum Socket: String, LenientEnum { case connected, disconnected, off, unknown }
    public enum Scope: String, LenientEnum { case optedIn = "opted_in", all, unknown }
    /// The team id; nil while its credential hasn't said which workspace it is for.
    public let team: String?
    public let name: String?
    public let credential: String
    public let me: MachineSlackUser?
    public let polledAt, backoffUntil: Date?
    public let error: String?
    public let socket: Socket
    public let quiet: Bool
    public let scope: Scope
    public let optedIn: Int
    public var id: String { team ?? "credential:\(credential)" }

    enum CodingKeys: String, CodingKey { case id, name, credential, me, polledAt, backoffUntil, error, socket, quiet, scope, optedIn }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        team = c.lenient(.id)
        name = c.lenient(.name)
        credential = c.lenient(.credential) ?? ""
        me = c.lenient(.me)
        polledAt = c.date(.polledAt)
        backoffUntil = c.date(.backoffUntil)
        error = c.lenient(.error)
        socket = c.lenient(.socket) ?? .unknown
        quiet = c.lenient(.quiet) ?? false
        scope = c.lenient(.scope) ?? .unknown
        optedIn = c.lenient(.optedIn) ?? 0
    }
}

/// `GET /slack/items`.
public struct MachineSlackSnapshot: Decodable, Equatable, Sendable {
    public var items: [MachineSlackItem]
    /// Items this build can't read: the rest still shows.
    public let unreadable: Int
    public var watches: [MachineSlackWatch]
    public let workspaces: [MachineSlackWorkspace]
    public let error: String?

    enum CodingKeys: String, CodingKey { case items, watches, workspaces, error }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let read = try c.decode(Lossy<MachineSlackItem>.self, forKey: .items)
        items = read.elements
        unreadable = read.unreadable
        watches = c.list(.watches)
        workspaces = c.list(.workspaces)
        error = c.lenient(.error)
    }

    /// Several workspaces: what is shown of one says which.
    public var mixes: Bool { workspaces.filter { $0.team != nil }.count > 1 }
}

/// `GET /slack/items/{id}/thread`: kept nowhere. With `error`, it is what the backend last stored.
public struct MachineSlackThread: Decodable, Equatable, Sendable {
    public struct Message: Decodable, Equatable, Sendable {
        public let ts: String
        public let author: MachineSlackUser
        public let text: String
        /// The text with its formatting; none from a machine that doesn't say.
        public let runs: [MachineSlackRun]
        public let files: [String]
        public let mine: Bool
        private struct File: Decodable { let name: String }
        enum CodingKeys: String, CodingKey { case ts, author, text, runs, files, mine }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            ts = try c.decode(String.self, forKey: .ts)
            author = try c.decode(MachineSlackUser.self, forKey: .author)
            text = c.lenient(.text) ?? ""
            let read = c.lenient(Lossy<MachineSlackRun>.self, .runs)
            // A piece that couldn't be read would leave words out: the plain text has them all.
            runs = read?.unreadable == 0 ? read?.elements ?? [] : []
            files = c.list(File.self, .files).map(\.name)
            mine = c.lenient(.mine) ?? false
        }
    }
    public let messages: [Message]
    /// More exist than are here.
    public let truncated: Bool
    public let error: String?
    enum CodingKeys: String, CodingKey { case messages, truncated, error }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        messages = try c.decode([Message].self, forKey: .messages)
        truncated = c.lenient(.truncated) ?? false
        error = c.lenient(.error)
    }
}

public struct MachineSlackUsergroup: Decodable, Equatable, Sendable, Identifiable {
    public let workspace: String?
    public let id, handle, name: String
}

public struct MachineSlackChannel: Decodable, Equatable, Sendable, Identifiable {
    public let workspace: String?
    public let id, name: String
}

// MARK: - The settings area

/// `values` of `settings/slack`, as far as Luna shows them. What it doesn't know stays as it is: only the
/// keys a patch names are sent.
public struct MachineSlackValues: Decodable, Equatable, Sendable {
    /// Minutes after midnight, on the machine's clock.
    public struct Quiet: Equatable, Sendable {
        public let start, end: Int
        public init(start: Int, end: Int) { (self.start, self.end) = (start, end) }
    }
    public struct Digest: Equatable, Sendable {
        public let workspace: String
        public let at: Int
        public init(workspace: String, at: Int) { (self.workspace, self.at) = (workspace, at) }
    }

    public let vips, muted, p0Keywords: [String]
    public let quietHours: Quiet?
    /// Seconds; one that isn't there has no clock.
    public let replyClocks: [MachineSlackPriority: Int]
    public let markRead: Bool
    public let scope: MachineSlackWorkspace.Scope
    public let intervalSeconds: Int
    public let digest: Digest?

    enum CodingKeys: String, CodingKey { case vips, muted, p0Keywords, quietHours, replyClocks, markRead, scope, intervalSeconds, digest }
    private struct QuietWire: Decodable { let start, end: String }
    private struct DigestWire: Decodable { let workspace, at: String }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        vips = c.lenient(.vips) ?? []
        muted = c.lenient(.muted) ?? []
        p0Keywords = c.lenient(.p0Keywords) ?? []
        quietHours = c.lenient(QuietWire.self, .quietHours).flatMap { q in Self.minutes(q.start).flatMap { s in Self.minutes(q.end).map { Quiet(start: s, end: $0) } } }
        let clocks = c.lenient([String: Int?].self, .replyClocks) ?? [:]
        replyClocks = Dictionary(uniqueKeysWithValues: MachineSlackPriority.allCases.compactMap { p in (clocks[p.rawValue] ?? nil).map { (p, $0) } })
        markRead = c.lenient(.markRead) ?? false
        scope = c.lenient(.scope) ?? .unknown
        intervalSeconds = c.lenient(.intervalSeconds) ?? 60
        digest = c.lenient(DigestWire.self, .digest).flatMap { d in Self.minutes(d.at).map { Digest(workspace: d.workspace, at: $0) } }
    }

    /// The values a change names, and no other.
    public static func patch(scope: MachineSlackWorkspace.Scope? = nil, vips: [String]? = nil, muted: [String]? = nil, p0Keywords: [String]? = nil,
                             quietHours: Quiet?? = nil, replyClocks: [MachineSlackPriority: Int?]? = nil, markRead: Bool? = nil,
                             intervalSeconds: Int? = nil, digest: Digest?? = nil) -> [String: WireValue] {
        var out: [String: WireValue] = [:]
        func list(_ l: [String]) -> WireValue { .array(l.map(WireValue.string)) }
        if let scope { out["scope"] = .string(scope.rawValue) }
        if let vips { out["vips"] = list(vips) }
        if let muted { out["muted"] = list(muted) }
        if let p0Keywords { out["p0Keywords"] = list(p0Keywords) }
        if let quietHours { out["quietHours"] = quietHours.map { ["start": .string(clock($0.start)), "end": .string(clock($0.end))] } ?? .null }
        if let replyClocks {
            out["replyClocks"] = .object(Dictionary(uniqueKeysWithValues: replyClocks.map { ($0.key.rawValue, $0.value.map(WireValue.int) ?? .null) }))
        }
        if let markRead { out["markRead"] = .bool(markRead) }
        if let intervalSeconds { out["intervalSeconds"] = .int(intervalSeconds) }
        if let digest { out["digest"] = digest.map { ["workspace": .string($0.workspace), "at": .string(clock($0.at))] } ?? .null }
        return out
    }

    /// "20:00" as minutes; nil for what isn't a time of day.
    static func minutes(_ text: String) -> Int? {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]) else { return nil }
        return parts[0] * 60 + parts[1]
    }
    static func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", (minutes / 60) % 24, minutes % 60) }
}
