import Foundation

/// A candidate that is no ticket yet (`GET /backlog`), in the machine's order (cost of delay over cost of doing).
public struct BacklogItem: Decodable, Equatable, Sendable, Identifiable {
    /// What it waits for: another item, or a card, with its state in the machine's words.
    public struct Blocker: Decodable, Equatable, Sendable {
        public let id: String
        public let kind: String?
        public let state: String?
        public var words: String { OpsText.line(id) + (state.map { " (\(OpsText.line($0)))" } ?? "") }
    }

    /// Where a report of it came from.
    public struct Source: Decodable, Equatable, Sendable {
        public let label: String
        public let link: URL?

        enum CodingKeys: String, CodingKey { case kind, type, repo, number, key, url, permalink }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let kind = c.lenient(String.self, .kind) ?? c.lenient(String.self, .type) ?? ""
            let number = c.lenient(WireID.self, .number).map { " #\($0.text)" } ?? ""
            let said = switch kind {
            case "github", "github_pr": (c.lenient(String.self, .repo) ?? "GitHub") + number
            case "jira": c.lenient(String.self, .key) ?? "Jira"
            case "slack": "Slack thread"
            case "": "Unknown source"
            default: kind.replacingOccurrences(of: "_", with: " ")
            }
            label = OpsText.line(said, max: 120)
            link = OpsText.link(c.lenient(String.self, .url) ?? c.lenient(String.self, .permalink))
        }
    }

    public let id: String
    public let title: String
    public let text: String
    public let repo: OpsRepo?
    public let size: String
    /// How many reports of it there are.
    public let demand: Int
    public let score: Double
    public let stale: Bool
    public let addedAt: String
    public let sources: [Source]
    /// False while something it depends on isn't there yet.
    public let isSchedulable: Bool
    public let blockedBy: [Blocker]

    enum CodingKeys: String, CodingKey { case id, title, text, repo, size, demand, score, stale, addedAt, sources, schedulable, blockedBy }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = OpsText.line(try c.decode(String.self, forKey: .title))
        text = OpsText.block(c.lenient(.text) ?? "")
        repo = c.lenient(.repo)
        size = OpsText.line(c.lenient(.size) ?? "", max: 4)
        demand = c.lenient(.demand) ?? 0
        score = c.lenient(.score) ?? 0
        stale = c.lenient(.stale) ?? false
        addedAt = c.lenient(.addedAt) ?? ""
        sources = c.list(.sources)
        isSchedulable = c.lenient(.schedulable) ?? true
        blockedBy = c.list(.blockedBy)
    }

    public var reports: String { OpsText.count(demand, "report") }

    /// "waits for b2 (in the backlog) and LUNA-4 (Build)"; nil when it can be a ticket.
    public var waitsFor: String? {
        guard !isSchedulable else { return nil }
        return blockedBy.isEmpty ? "waits for something it depends on" : "waits for " + OpsText.list(blockedBy.map(\.words))
    }

    public static func sections(_ items: [BacklogItem], matching query: String = "") -> [OpsSection<BacklogItem>] {
        let shown = items.filter { i in OpsText.matches(query, [i.title, i.text, i.repo?.label ?? ""] + i.sources.map(\.label)) }
        var order: [String] = [], groups: [String: [BacklogItem]] = [:]
        for item in shown {
            let title = item.repo?.label ?? "No repository"
            if groups[title] == nil { order.append(title) }
            groups[title, default: []].append(item)
        }
        return order.map { OpsSection(title: $0, items: groups[$0] ?? []) }
    }
}

extension MachineClient {
    public enum BacklogAction: String, Sendable { case promote, bump, decline }

    public func backlog() async throws -> [BacklogItem] {
        let list: Lossy<BacklogItem> = try await send("GET", OpsPaths.backlog)
        return list.elements
    }

    /// `promote` makes a card of it, `bump` is one more report, `decline` removes it.
    public func backlog(_ action: BacklogAction, _ id: String) async throws {
        try await perform("POST", OpsPaths.backlogItem(id, action.rawValue), body: [String: String](), wait: Self.writeTimeout)
    }
}
