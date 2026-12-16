import Foundation

/// A ticket the Ticket Machine holds (`GET /tickets`): what it says, what the machine makes of it, and the
/// drafts waiting for a tap. All of it is a stranger's text.
public struct OpsTicket: Decodable, Equatable, Sendable, Identifiable {
    /// `hash` goes back with the tap: a draft that changed since it was read is refused.
    public struct Draft: Decodable, Equatable, Sendable, Identifiable {
        public struct Child: Equatable, Sendable, Identifiable {
            public let n: Int
            public let title: String
            public let goal: String
            public let criteria: [String]
            public let lines: Int?
            public let after: [Int]
            public var id: Int { n }
            /// "2. Two, about 120 lines, after 1".
            public var line: String {
                "\(n). \(title)" + (lines.map { ", about \($0) lines" } ?? "") + (after.isEmpty ? "" : ", after \(OpsText.list(after.map(String.init)))")
            }
        }

        private struct WireChild: Decodable {
            let title, goal: String?
            let criteria: [String]
            let lines: Int?
            let after: [Int]
            enum CodingKeys: String, CodingKey { case title, goal, criteria = "acceptance_criteria", lines = "est_loc", after = "depends_on" }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                title = c.lenient(.title)
                goal = c.lenient(.goal)
                criteria = c.list(.criteria)
                lines = c.lenient(.lines)
                after = c.list(.after)
            }
        }

        public let id: String
        public let kind: String
        public let status: String
        public let text: String
        public let hash: String
        /// A split's tickets, as a tap would make them; empty on any other draft.
        public let children: [Child]

        enum CodingKeys: String, CodingKey { case id, kind, status, text, hash, children }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            kind = c.lenient(.kind) ?? ""
            status = c.lenient(.status) ?? ""
            text = OpsText.block(c.lenient(.text) ?? "")
            hash = try c.decode(String.self, forKey: .hash)
            let wire: [WireChild] = c.list(.children)
            children = wire.enumerated().map { i, w in
                Child(n: i + 1, title: OpsText.line(w.title ?? "Untitled"), goal: OpsText.line(w.goal ?? ""), criteria: w.criteria.map { OpsText.line($0) },
                      lines: w.lines, after: w.after)
            }
        }

        /// A person can still act on it.
        public var isWaiting: Bool { status == "waiting" || status == "edited" }
        public var isSplit: Bool { kind == "split" }
        public var kindLabel: String { OpsText.words(kind) }
    }

    public struct Assessment: Decodable, Equatable, Sendable {
        public struct SubScore: Equatable, Sendable, Identifiable {
            public let name: String
            public let value: Double
            public let confidence: Double?
            public var id: String { name }
        }
        private struct WireScore: Decodable { let value: Double?; let confidence: Double? }
        private struct Recommendation: Decodable { let action: String?; let reason: String? }
        private struct Split: Decodable { let failed: String? }

        public let outcome: String
        /// "P1 · M · low blast radius · 0.80".
        public let facts: String
        public let subScores: [SubScore]
        public let recommendation: String?
        public let reason: String?
        /// Why it couldn't be split.
        public let splitFailed: String?

        enum CodingKeys: String, CodingKey { case outcome, priority, size, blastRadius, score, subScores, recommendation, split }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            outcome = c.lenient(.outcome) ?? ""
            let words = [c.lenient(String.self, .priority), c.lenient(String.self, .size), c.lenient(String.self, .blastRadius).map { "\($0) blast radius" },
                         c.lenient(Double.self, .score).map { String(format: "%.2f", $0) }]
            facts = words.compactMap { $0.map { OpsText.line($0, max: 40) } }.joined(separator: " · ")
            let scores: [String: WireScore] = c.lenient(.subScores) ?? [:]
            subScores = scores.map { SubScore(name: OpsText.line($0.replacingOccurrences(of: "_", with: " ")), value: $1.value ?? 0, confidence: $1.confidence) }.sorted { $0.name < $1.name }
            let said: Recommendation? = c.lenient(.recommendation)
            recommendation = said?.action.map { OpsText.line($0.replacingOccurrences(of: "_", with: " ")) }
            reason = said?.reason.map { OpsText.line($0) }
            splitFailed = c.lenient(Split.self, .split)?.failed.map { OpsText.line($0) }
        }
    }

    private struct Canonical: Decodable {
        struct Person: Decodable { let name: String?; let id: String? }
        struct Links: Decodable {
            let blocks, duplicates: [String]
            enum CodingKeys: String, CodingKey { case blocks, duplicates }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                blocks = c.list(.blocks)
                duplicates = c.list(.duplicates)
            }
        }
        let tool, title, description, permalink: String?
        let reporter: Person?
        let links: Links?
        let labels: [String]
        enum CodingKeys: String, CodingKey { case tool, title, description, permalink, reporter, links, labels }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            tool = c.lenient(.tool)
            title = c.lenient(.title)
            description = c.lenient(.description)
            permalink = c.lenient(.permalink)
            reporter = c.lenient(.reporter)
            links = c.lenient(.links)
            labels = c.list(.labels)
        }
    }
    private struct Clocks: Decodable {
        let overdue: [String]
        enum CodingKeys: String, CodingKey { case overdue }
        init(from decoder: Decoder) throws { overdue = (try decoder.container(keyedBy: CodingKeys.self)).list(.overdue) }
    }

    public let key: String
    /// "jira", "github".
    public let tool: String
    public let title: String
    public let text: String
    public let reporter: String?
    public let labels: [String]
    public let linked: [String]
    public let link: URL?
    public let status: String?
    public let assessments: [Assessment]
    public let drafts: [Draft]
    /// The board's card made of it.
    public let cardId: String?
    /// The clocks past their time, by name.
    public let overdue: [String]
    /// Where a split's tickets are made.
    public let splitTarget: String?
    public let repo: OpsRepo?
    public var id: String { key }

    enum CodingKeys: String, CodingKey { case key, canonical, status, assessments, drafts, cardId, clocks, splitTarget, repo }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        let said: Canonical? = c.lenient(.canonical)
        tool = OpsText.line(said?.tool ?? "")
        title = OpsText.line(said?.title ?? "")
        text = OpsText.block(said?.description ?? "")
        reporter = (said?.reporter?.name ?? said?.reporter?.id).map { OpsText.line($0, max: 80) }
        labels = (said?.labels ?? []).map { OpsText.line($0, max: 40) }
        linked = ((said?.links?.blocks ?? []) + (said?.links?.duplicates ?? [])).map { OpsText.line($0, max: 60) }
        link = OpsText.link(said?.permalink)
        status = c.lenient(.status)
        assessments = c.list(.assessments)
        drafts = c.list(.drafts)
        cardId = c.lenient(.cardId)
        overdue = (c.lenient(Clocks.self, .clocks)?.overdue ?? []).map { OpsText.line($0.replacingOccurrences(of: "_", with: " ")) }
        splitTarget = c.lenient(String.self, .splitTarget).flatMap { $0.isEmpty ? nil : OpsText.line($0, max: 80) }
        repo = c.lenient(.repo)
    }

    /// The latest assessment that scored it.
    public var scored: Assessment? { assessments.last { $0.outcome == "workable" } }
    public var waiting: [Draft] { drafts.filter(\.isWaiting) }
    public var statusLabel: String { status.map { OpsText.line($0.replacingOccurrences(of: "_", with: " ")) } ?? "new" }
    public var keyLabel: String { OpsText.line(key, max: 60) }

    /// What a tap on a draft does, outside the machine.
    public func effect(of draft: Draft) -> String {
        guard draft.isSplit, !draft.children.isEmpty else { return "Posts to \(keyLabel)" }
        return "Creates \(OpsText.count(draft.children.count, "ticket")) in \(splitTarget ?? "its own project") and comments on \(keyLabel)"
    }

    /// Why a draft's text can't be another; nil when it can.
    public func canEdit(_ draft: Draft) -> String? { draft.isSplit ? "a split can't be edited" : nil }

    public static func sections(_ tickets: [OpsTicket], matching query: String = "") -> [OpsSection<OpsTicket>] {
        let shown = tickets.filter { OpsText.matches(query, [$0.key, $0.title, $0.repo?.label ?? "", $0.statusLabel]) }
        return [OpsSection(title: "Waiting on you", items: shown.filter { !$0.waiting.isEmpty }),
                OpsSection(title: "Assessed by the Harness", items: shown.filter(\.waiting.isEmpty))].filter { !$0.items.isEmpty }
    }
}

extension MachineClient {
    public func opsTickets() async throws -> [OpsTicket] {
        let list: Lossy<OpsTicket> = try await send("GET", OpsPaths.tickets)
        return list.elements
    }

    private struct Tap: Encodable { let draft: String; var hash: String?; var text: String? }

    /// Posts the draft as it was read.
    public func approveTicket(_ key: String, _ draft: OpsTicket.Draft) async throws {
        try await perform("POST", OpsPaths.ticket(key, "approve"), body: Tap(draft: draft.id, hash: draft.hash), wait: Self.writeTimeout)
    }
    /// Posts the person's text in the draft's place.
    public func editTicket(_ key: String, _ draft: OpsTicket.Draft, text: String) async throws {
        try await perform("POST", OpsPaths.ticket(key, "edit"), body: Tap(draft: draft.id, hash: draft.hash, text: text), wait: Self.writeTimeout)
    }
    /// Keeps the draft and never posts it.
    public func ignoreTicket(_ key: String, _ draft: OpsTicket.Draft) async throws {
        try await perform("POST", OpsPaths.ticket(key, "ignore"), body: Tap(draft: draft.id))
    }
    /// A card on the board; nothing is written to the ticket. The card's id.
    public func cardTicket(_ key: String) async throws -> String {
        struct Made: Decodable { let id: String }
        let made: Made = try await send("POST", OpsPaths.ticket(key, "card"), body: [String: String](), accept: [200, 201], wait: Self.writeTimeout)
        return made.id
    }
    /// Into the backlog, by its score.
    public func scheduleTicket(_ key: String) async throws {
        try await perform("POST", OpsPaths.ticket(key, "backlog"), body: [String: String](), wait: Self.writeTimeout)
    }
}
