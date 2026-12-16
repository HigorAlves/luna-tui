import Foundation

/// How a harness starts a ticket: which agent, and what it is sent for the
/// ticket and for your reply. Data, never code Luna runs. A Claude Code
/// plugin ships one as `luna-harness.json` at its root; Settings writes the
/// user's own; two are built in. `docs/notch/HARNESS.md` is the authors' guide.
struct HarnessRecipe: Identifiable, Codable, Equatable, Sendable {
    enum Agent: String, Codable, Sendable {
        case claudeCode = "claude-code"
        case codex

        var kind: AgentKind { self == .codex ? .codex : .claudeCode }
    }

    /// When the ticket's run counts as done.
    enum DoneWhen: String, Codable, Sendable {
        /// Its pull request is merged.
        case prMerged
        /// The harness says so (`task_status done`).
        case reported
    }

    /// Where the recipe came from; not part of the file.
    enum Source: Equatable, Sendable {
        case builtIn
        case plugin(String)
        case user
    }

    static let schemaVersion = 1
    static let claudeCodeId = "builtin.claude-code"
    static let codexId = "builtin.codex"

    var schema = HarnessRecipe.schemaVersion
    /// Unique among the catalog: `builtin.…`, `plugin.<name>`, `user.<uuid>`.
    var id: String
    var name: String
    var agent: Agent
    /// A Claude Code plugin the session needs, by name: Start says so when it is not installed.
    var needsPlugin: String? = nil
    /// What the agent is sent first. Placeholders: `{{task.title}}`, `{{task.notes}}`,
    /// `{{task.subtasks}}`, `{{task.id}}`, `{{task.kind}}`, `{{task.labels}}`,
    /// `{{task.brief}}` (the built-ins' whole prompt), `{{project.name}}`.
    var start: String
    /// What your reply is sent as. Placeholder: `{{comment}}`.
    var reply = "{{comment}}"
    /// The harness's phases in order, for the ticket's "phase 6 of 9".
    var phases: [String] = []
    var doneWhen: DoneWhen = .prMerged
    var model: String? = nil
    var mode: String? = nil

    /// Set by the catalog, not read from the file.
    var source: Source = .user

    enum CodingKeys: String, CodingKey {
        case schema, id, name, agent, needsPlugin, start, reply, phases, doneWhen, model, mode
    }

    init(id: String, name: String, agent: Agent, needsPlugin: String? = nil, start: String, reply: String = "{{comment}}",
         phases: [String] = [], doneWhen: DoneWhen = .prMerged, source: Source = .user) {
        self.id = id; self.name = name; self.agent = agent; self.needsPlugin = needsPlugin; self.start = start
        self.reply = reply; self.phases = phases; self.doneWhen = doneWhen; self.source = source
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decodeIfPresent(Int.self, forKey: .schema) ?? 1
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? "user.\(UUID().uuidString)"
        name = try c.decode(String.self, forKey: .name)
        agent = try c.decodeIfPresent(Agent.self, forKey: .agent) ?? .claudeCode
        needsPlugin = try c.decodeIfPresent(String.self, forKey: .needsPlugin)
        start = try c.decodeIfPresent(String.self, forKey: .start) ?? "{{task.brief}}"
        reply = try c.decodeIfPresent(String.self, forKey: .reply) ?? "{{comment}}"
        phases = try c.decodeIfPresent([String].self, forKey: .phases) ?? []
        doneWhen = try c.decodeIfPresent(DoneWhen.self, forKey: .doneWhen) ?? .prMerged
        model = try c.decodeIfPresent(String.self, forKey: .model)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
    }

    static let builtIns: [HarnessRecipe] = [
        HarnessRecipe(id: claudeCodeId, name: "Claude Code", agent: .claudeCode, start: "{{task.brief}}", source: .builtIn),
        HarnessRecipe(id: codexId, name: "Codex", agent: .codex, start: "{{task.brief}}", source: .builtIn),
    ]

    /// Every placeholder a template may use.
    static let placeholders: Set<String> = ["task.title", "task.notes", "task.description", "task.acceptance", "task.subtasks", "task.pr", "task.branch", "task.id", "task.kind",
                                            "task.labels", "task.brief", "task.criteria", "project.name", "project.folder", "comment"]
    /// What Start can fill: every placeholder but a reply's `{{comment}}`.
    static var startPlaceholders: Set<String> { placeholders.subtracting(["comment"]) }

    /// The placeholders a template names that are not ones Luna fills: a
    /// recipe naming one is refused, so nothing unexpected is sent.
    static func unknownPlaceholders(in template: String) -> [String] {
        named(in: template).filter { !placeholders.contains($0) }
    }

    static func named(in template: String) -> [String] {
        var out: [String] = []
        var rest = Substring(template)
        while let open = rest.range(of: "{{") {
            guard let close = rest[open.upperBound...].range(of: "}}") else { break }
            out.append(rest[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespaces))
            rest = rest[close.upperBound...]
        }
        return out
    }

    /// Why a recipe will not load, or nil.
    var problem: String? {
        if schema != Self.schemaVersion { return "Its luna-harness.json says schema \(schema); Luna reads \(Self.schemaVersion)." }
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "It has no name." }
        let unknown = Self.unknownPlaceholders(in: start) + Self.unknownPlaceholders(in: reply)
        if !unknown.isEmpty { return "It uses placeholders Luna doesn't fill: " + unknown.map { "{{\($0)}}" }.joined(separator: ", ") + "." }
        return nil
    }
}

/// Fills a recipe's templates from the ticket's own fields, and nothing else.
enum HarnessPrompt {
    /// `folder` is the project's folder on this Mac, when Start knows it.
    nonisolated static func values(task: BoardTask, board: Board, folder: URL? = nil) -> [String: String] {
        let subtasks = task.checklist.map { "- [\($0.done ? "x" : " ")] \($0.text)" }.joined(separator: "\n")
        return [
            "task.title": task.title,
            "task.notes": task.brief.trimmingCharacters(in: .whitespacesAndNewlines),
            "task.description": task.brief.trimmingCharacters(in: .whitespacesAndNewlines),
            "task.acceptance": BoardLogic.checks(task.acceptance),
            "task.criteria": BoardLogic.checks(task.acceptance),
            "task.pr": task.pullRequest?.url.absoluteString ?? "",
            "task.branch": task.branch ?? "",
            "task.subtasks": subtasks,
            "task.id": board.displayId(of: task) ?? task.id.uuidString,
            "task.kind": task.kind.label,
            "task.labels": task.labels.joined(separator: ", "),
            "task.brief": BoardLogic.briefPrompt(for: task),
            "project.name": board.project(task.projectId)?.name ?? "",
            "project.folder": folder?.path ?? "",
        ]
    }

    /// The template with each known placeholder filled. Lines left empty by
    /// an empty value collapse, so "Acceptance:" with no subtasks reads clean.
    nonisolated static func fill(_ template: String, values: [String: String]) -> String {
        var out = template
        for name in HarnessRecipe.named(in: template) {
            guard let v = values[name] else { continue }
            out = out.replacingOccurrences(of: "{{\(name)}}", with: v)
            out = out.replacingOccurrences(of: "{{ \(name) }}", with: v)
        }
        while out.contains("\n\n\n") { out = out.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The first prompt a session started from a ticket is sent: the recipe's, its placeholders filled from the ticket.
    nonisolated static func start(_ recipe: HarnessRecipe, task: BoardTask, board: Board, folder: URL? = nil) -> String {
        fill(recipe.start, values: values(task: task, board: board, folder: folder))
    }

    nonisolated static func reply(_ recipe: HarnessRecipe, comment: String) -> String {
        fill(recipe.reply, values: ["comment": comment])
    }
}
