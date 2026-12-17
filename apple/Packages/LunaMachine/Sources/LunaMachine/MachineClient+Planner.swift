import Foundation

// The planner's entities (contract: "The planner"). Paths and wire types; the calls are the tickets
// domain's to add here.

extension MachineClient {
    public enum PlannerPaths {
        /// `GET` (comments and subtasks with `?taskId=`) and `POST` (neither: they are written under their ticket).
        public static func list(_ entity: StreamEntity.Kind) -> MachinePath { MachinePath("planner", entity.rawValue) }
        public static func item(_ entity: StreamEntity.Kind, _ id: String) -> MachinePath { MachinePath("planner", entity.rawValue, id) }
    }
}

public struct PlannerProject: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let seq: Int?
    public internal(set) var name: String
    public internal(set) var prefix: String?
    public internal(set) var hue: Double?
    public internal(set) var repo: String?
    public internal(set) var recipeId: String?
    public internal(set) var archived: Bool
    /// A calendar month's; only `PUT /budgets/project/{id}` writes it.
    public let budgetUsd: Double?
    /// The client's own (Luna's session choices for it), kept whole and never read by the machine.
    public internal(set) var client: [String: WireValue]?
    /// Off, the machine starts no new work for it; a machine that doesn't say: on.
    public internal(set) var active: Bool = true

    enum CodingKeys: String, CodingKey { case id, seq, name, prefix, hue, repo, recipeId, archived, budgetUsd, client, active }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        seq = c.lenient(.seq)
        name = try c.decode(String.self, forKey: .name)
        prefix = c.lenient(.prefix)
        hue = c.lenient(.hue)
        repo = c.lenient(.repo)
        recipeId = c.lenient(.recipeId)
        archived = c.lenient(.archived) ?? false
        budgetUsd = c.lenient(.budgetUsd)
        client = c.lenient(.client)
        active = c.lenient(.active) ?? true
    }
}

public struct PlannerLabel: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let seq: Int?
    public internal(set) var name: String
    public internal(set) var hue: Double?
    public internal(set) var excludedFromCapacity: Bool

    enum CodingKeys: String, CodingKey { case id, seq, name, hue, excludedFromCapacity }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        seq = c.lenient(.seq)
        name = try c.decode(String.self, forKey: .name)
        hue = c.lenient(.hue)
        excludedFromCapacity = c.lenient(.excludedFromCapacity) ?? false
    }
}

public struct PlannerTemplate: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let seq: Int?
    public internal(set) var title: String
    public internal(set) var brief: String?
    public internal(set) var estimateMinutes: Int?
    public internal(set) var manualPriority: TicketPlan.Priority?
    public internal(set) var labels: [String]
    public internal(set) var subtasks: [String]
    public internal(set) var projectId: String?

    enum CodingKeys: String, CodingKey { case id, seq, title, brief, estimateMinutes, manualPriority, labels, subtasks, projectId }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        seq = c.lenient(.seq)
        title = try c.decode(String.self, forKey: .title)
        brief = c.lenient(.brief)
        estimateMinutes = c.lenient(.estimateMinutes)
        manualPriority = c.lenient(.manualPriority)
        labels = c.list(.labels)
        subtasks = c.list(.subtasks)
        projectId = c.lenient(.projectId)
    }
}

public struct PlannerRecurrence: Decodable, Equatable, Sendable, Identifiable {
    public struct Rule: Codable, Equatable, Sendable {
        public enum Kind: String, LenientEnum { case daily, weekdays, weekly, everyNDays, monthly, unknown }
        public let kind: Kind
        public let days: [Int]?
        public let n: Int?
        public let day: Int?
    }
    public let id: String
    public let seq: Int?
    /// Nil when this build can't read it: never taken for another rule.
    public internal(set) var rule: Rule?
    public internal(set) var startDay: String?
    public internal(set) var atMinute: Int?
    public internal(set) var templateId: String?
    public internal(set) var stoppedAfter: String?

    enum CodingKeys: String, CodingKey { case id, seq, rule, startDay, atMinute, templateId, stoppedAfter }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        seq = c.lenient(.seq)
        rule = c.lenient(.rule)
        startDay = c.lenient(.startDay)
        atMinute = c.lenient(.atMinute)
        templateId = c.lenient(.templateId)
        stoppedAfter = c.lenient(.stoppedAfter)
    }
}

/// `filter` and `options` are the client's own: the machine stores them and reads neither.
public struct PlannerView: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let seq: Int?
    public internal(set) var name: String
    public internal(set) var filter: WireValue?
    public internal(set) var options: WireValue?
}

/// Its id is the day, "yyyy-MM-dd".
public struct PlannerDay: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let seq: Int?
    public internal(set) var plannedAt: String?
    public internal(set) var shutDownAt: String?
}

/// Append only; the outbox's `focus` entries are its bodies.
public struct PlannerFocus: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let seq: Int?
    public let taskId: String?
    public let day: String
    public let seconds: Int
    public let at: String

    public init(id: String, taskId: String?, day: String, seconds: Int, at: String) {
        (self.id, seq, self.taskId, self.day, self.seconds, self.at) = (id, nil, taskId, day, seconds, at)
    }
}

/// A block of a day kept for focus, Luna's own: stored and streamed by the machine, read by nothing there.
public struct PlannerFocusBlock: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let seq: Int?
    public internal(set) var day: String
    public internal(set) var startMinute: Int
    public internal(set) var minutes: Int
    public internal(set) var taskId: String?
}

/// The manual order of the cards of one board column, for a project or (no `projectId`) for all: Luna's own, stored and
/// streamed by the machine, read by nothing there. One row per project and column.
public struct PlannerBoardOrder: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let seq: Int?
    public internal(set) var projectId: String?
    /// One of the machine's eight column names: "Intake", "Triage", "Plan"...
    public internal(set) var column: String
    /// The cards, first to last: up to 2000.
    public internal(set) var ids: [String]
    /// What a row holds at most.
    public static let limit = 2000
}

/// `luna-harness.json`'s fields (docs/notch/HARNESS.md); those a CLI alone reads are the client's.
public struct PlannerRecipe: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let seq: Int?
    public internal(set) var name: String
    public internal(set) var agent: String?
    public internal(set) var needsPlugin: WireValue?
    public internal(set) var start: WireValue?
    public internal(set) var reply: WireValue?
    public internal(set) var phases: WireValue?
    public internal(set) var doneWhen: WireValue?
    public internal(set) var model: String?
    public internal(set) var mode: String?

    enum CodingKeys: String, CodingKey { case id, seq, name, agent, needsPlugin, start, reply, phases, doneWhen, model, mode }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        seq = c.lenient(.seq)
        name = try c.decode(String.self, forKey: .name)
        agent = c.lenient(.agent)
        needsPlugin = c.lenient(.needsPlugin)
        start = c.lenient(.start)
        reply = c.lenient(.reply)
        phases = c.lenient(.phases)
        doneWhen = c.lenient(.doneWhen)
        model = c.lenient(.model)
        mode = c.lenient(.mode)
    }
}
