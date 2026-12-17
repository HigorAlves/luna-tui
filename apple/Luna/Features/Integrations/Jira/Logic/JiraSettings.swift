import Foundation

/// The board's stages as Jira sees them: the eight, plus the two states a
/// run can be in that are worth a status of their own.
enum JiraStage: String, CaseIterable, Codable, Sendable {
    case intake, triage, approved, build, verify, evidence, ship, done
    case waiting, blocked

    /// The machine's third stage is Plan; its saved key stays "approved".
    init(_ stage: BoardStage) {
        self = stage == .plan ? .approved : JiraStage(rawValue: stage.rawValue)!
    }

    var name: String {
        switch self {
        case .waiting: "Waiting on you"
        case .blocked: "Run blocked"
        case .approved: BoardStage.plan.name
        default:       BoardStage(rawValue: rawValue)!.name
        }
    }

    /// Intake never moves its issue: a new issue lands there as it is.
    var moves: Bool { self != .intake }
}

/// One board project's Jira as the machine has it in force: the Jira project
/// and site, what the intake takes in, how a branch is named, and which status
/// each stage moves the issue to. Read from the project's settings
/// (`MachineJiraDomain.settings`); edited only in the project's modal.
struct JiraProjectSettings: Equatable, Sendable {
    static let defaultBranch = "{type}/{key}"

    /// `PLAT`; empty = not linked to Jira.
    var projectKey = ""
    /// The site the project is on.
    var site: String? = nil
    /// New matches land in Intake. Empty takes nothing in.
    var intakeJQL = ""
    var branch = JiraProjectSettings.defaultBranch
    /// A stage's raw value → the status its issue moves to. Missing: Don't move.
    var statuses: [String: String] = [:]

    init(projectKey: String = "") {
        self.projectKey = projectKey
    }

    var isLinked: Bool { !projectKey.isEmpty }
    var takesIn: Bool { !intakeJQL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The status `stage` moves its issue to; nil = Don't move. Intake never moves.
    func status(for stage: JiraStage) -> String? {
        guard stage.moves, let s = statuses[stage.rawValue]?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        return s
    }

    mutating func setStatus(_ status: String?, for stage: JiraStage) {
        guard stage.moves else { return }
        let s = status?.trimmingCharacters(in: .whitespaces) ?? ""
        statuses[stage.rawValue] = s.isEmpty ? nil : s
    }
}

/// A branch named from its issue, the machine's rules: `{type}`, `{key}`,
/// `{slug}`, `{route}`, `{id}`; a pattern must carry `{key}` or `{id}`, so
/// two tickets never share one.
enum JiraBranch {
    static let tokens = ["{type}", "{key}", "{slug}", "{route}", "{id}"]

    /// Why a pattern can't be used, or nil when it can.
    static func problem(_ pattern: String) -> String? {
        if !pattern.contains("{key}") && !pattern.contains("{id}") {
            return "Needs {key} or {id}, so every ticket gets its own branch"
        }
        let unknown = placeholders(in: pattern).filter { !tokens.contains($0) }
        if let first = unknown.first { return "\(first) isn't one of \(tokens.joined(separator: " "))" }
        return nil
    }

    /// The issue type as a branch segment: Story → story, Tech Debt → tech-debt; none → task.
    static func type(_ issueType: String?) -> String {
        let t = dashed((issueType ?? "").trimmingCharacters(in: .whitespaces).lowercased())
        return t.isEmpty ? "task" : t
    }

    /// Lowercase ascii words joined by "-", 40 at most. Never empty.
    static func slug(_ text: String) -> String {
        var s = String(dashed(text.lowercased()).prefix(40))
        while s.hasSuffix("-") { s.removeLast() }
        return s.isEmpty ? "task" : s
    }

    /// The branch for an issue from the pattern, cleaned as git takes it; nil when nothing is left.
    static func name(_ pattern: String, issueType: String?, key: String, title: String = "", route: String = "", id: String = "") -> String? {
        let rendered = pattern
            .replacingOccurrences(of: "{type}", with: type(issueType))
            .replacingOccurrences(of: "{key}", with: key)
            .replacingOccurrences(of: "{slug}", with: slug(title))
            .replacingOccurrences(of: "{route}", with: route)
            .replacingOccurrences(of: "{id}", with: String(id.prefix(8)))
        var clean = rendered.replacing(/[\s~^:?*\[\]\\]+/, with: "-")
        clean = clean.replacing(/\/{2,}/, with: "/")
        clean = clean.replacing(/^\/+|\/+$/, with: "")
        clean = clean.replacing(/\.\.+/, with: ".")
        return clean.isEmpty ? nil : clean
    }

    /// Every `{word}` in a text, in order.
    static func placeholders(in text: String) -> [String] {
        text.matches(of: /\{[A-Za-z_]+\}/).map { String($0.output) }
    }

    /// Runs of anything but a–z and 0–9 as one "-", none at the edges.
    private static func dashed(_ text: String) -> String {
        text.replacing(/[^a-z0-9]+/, with: "-").replacing(/^-+|-+$/, with: "")
    }
}

/// A linked ticket's branch and pull request, named from its issue.
extension JiraBranch {

    /// The branch a linked ticket's work is named for, from its project's
    /// pattern (`JiraBranch.name`), the machine's: a name another branch already
    /// has gets `-{id}` (the ticket's first eight). Nil for a ticket with no
    /// issue, or a pattern that can't be used.
    nonisolated static func name(for task: BoardTask, pattern: String, existing: [String] = []) -> String? {
        guard let link = task.jira, JiraBranch.problem(pattern) == nil else { return nil }
        let id = String(task.id.uuidString.lowercased().prefix(8))
        guard let name = JiraBranch.name(pattern, issueType: link.issueType, key: link.key, title: task.title, id: id) else { return nil }
        return existing.contains(name) ? "\(name)-\(id)" : name
    }

    /// A pull request's title for a linked ticket: "PLAT-412: Notch keeps asking";
    /// a title that already starts with its key is left as it is.
    nonisolated static func pullRequestTitle(_ title: String, for task: BoardTask?) -> String {
        guard let key = task?.jira?.key, !title.hasPrefix(key) else { return title }
        return "\(key): \(title)"
    }

    /// A pull request's body for a linked ticket ends with "Jira: <the issue's page>", once.
    nonisolated static func pullRequestBody(_ body: String, for task: BoardTask?) -> String {
        guard let link = task?.jira, !link.url.isEmpty else { return body }
        let line = "Jira: \(link.url)"
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix(line) { return text }
        return text.isEmpty ? line : "\(text)\n\n\(line)"
    }
}
