import Foundation

// Jira (contract: "Jira sites and Slack workspaces"; the shapes are the machine's `jira-issues.openapi.ts` and
// `jira.openapi.ts`). Several sites: an issue is named by its site and its key, everywhere. A route that
// creates or sends carries an `Idempotency-Key`. Nothing of an issue's text is logged or kept.

extension MachineClient {
    public enum JiraPaths {
        public static let status = MachinePath("jira", "status")
        /// `?q=`, and `?site=` when several are configured.
        public static let search = MachinePath("jira", "search")
        /// `?view=`; `POST` makes an issue with no ticket.
        public static let issues = MachinePath("jira", "issues")
        public static func issue(_ ref: JiraRef) -> MachinePath { MachinePath("jira", "issues", ref.site, ref.key) }
        public static func comments(_ ref: JiraRef) -> MachinePath { issue(ref).appending("comments") }
        public static func transitions(_ ref: JiraRef) -> MachinePath { issue(ref).appending("transitions") }
        public static let `import` = MachinePath("jira", "import")
        public static func issueTypes(site: String, project: String) -> MachinePath { MachinePath("jira", "sites", site, "projects", project, "issue-types") }
        /// `?site=`, or every site's.
        public static let projects = MachinePath("jira", "projects")
        public static func statuses(site: String, project: String) -> MachinePath { MachinePath("jira", "sites", site, "projects", project, "statuses") }
        /// Each repo's Jira site and project, as its settings say.
        public static let mapping = MachinePath("jira", "mapping")
        /// `POST` links, `DELETE` unlinks.
        public static func link(_ ticket: String) -> MachinePath { MachinePath("tasks", ticket, "jira") }
        public static func create(_ ticket: String) -> MachinePath { MachinePath("tasks", ticket, "jira", "create") }
    }

    // MARK: Read

    /// Every site, asked now who its credential is.
    public func jiraStatus() async throws -> MachineJiraStatus { try await send("GET", JiraPaths.status) }

    public func jiraIssues(_ view: MachineJiraView, site: String? = nil, query: String? = nil) async throws -> MachineJiraPage {
        try await send("GET", JiraPaths.issues, query: Self.query(["view": view.rawValue, "site": site, "q": query]))
    }

    public func jiraIssue(_ ref: JiraRef) async throws -> MachineJiraIssue { try await send("GET", JiraPaths.issue(ref)) }

    /// A key, or words; on every site unless one is named.
    public func jiraSearch(_ text: String, site: String? = nil) async throws -> [MachineJiraHit] {
        let hits: Lossy<MachineJiraHit> = try await send("GET", JiraPaths.search, query: Self.query(["q": text, "site": site]))
        return hits.elements
    }

    public func jiraTransitions(_ ref: JiraRef) async throws -> [MachineJiraTransition] {
        let list: MachineList<MachineJiraTransition> = try await send("GET", JiraPaths.transitions(ref))
        return list.items
    }

    public func jiraIssueTypes(site: String, project: String) async throws -> [MachineJiraIssueType] {
        let list: MachineList<MachineJiraIssueType> = try await send("GET", JiraPaths.issueTypes(site: site, project: project))
        return list.items
    }

    /// The projects a site's token can see (every site's when none is named): a project's Jira settings pick from them.
    public func jiraProjects(site: String? = nil) async throws -> [MachineJiraProject] {
        let read: MachineJiraProjects = try await send("GET", JiraPaths.projects, query: Self.query(["site": site]))
        return read.projects
    }

    /// The statuses a project's workflows use: what a stage may move an issue to.
    public func jiraStatuses(site: String, project: String) async throws -> [MachineJiraStatusName] {
        let list: MachineList<MachineJiraStatusName> = try await send("GET", JiraPaths.statuses(site: site, project: project))
        return list.items
    }

    /// Every repo's Jira site and project: which projects share one.
    public func jiraRepoMapping() async throws -> [MachineJiraRepoMap] {
        let list: MachineList<MachineJiraRepoMap> = try await send("GET", JiraPaths.mapping)
        return list.items
    }

    // MARK: Write, each from a person's click

    public func jiraComment(_ markdown: String, on ref: JiraRef, key: String) async throws {
        let _: MachineJiraPosted = try await send("POST", JiraPaths.comments(ref), body: ["body": markdown], .key(key), accept: [200, 201], wait: Self.writeTimeout)
    }

    /// The issue after the move.
    public func jiraMove(_ ref: JiraRef, transition id: String, fields: [String: WireValue] = [:], key: String) async throws -> MachineJiraIssue {
        struct Body: Encodable { let id: String; let fields: [String: WireValue]? }
        return try await send("POST", JiraPaths.transitions(ref), body: Body(id: id, fields: fields.isEmpty ? nil : fields), .key(key), wait: Self.writeTimeout)
    }

    public func jiraCreate(_ issue: MachineJiraNewIssue, key: String) async throws -> MachineJiraRow {
        try await send("POST", JiraPaths.issues, body: issue, .key(key), accept: [200, 201], wait: Self.writeTimeout)
    }

    /// One result per issue, in order; an issue with an open ticket answers it.
    public func jiraImport(_ refs: [JiraRef], repo: String? = nil, project: String? = nil, key: String) async throws -> [MachineJiraImported] {
        struct Body: Encodable { let issues: [JiraRef]; let repo: String?; let projectId: String? }
        let list: MachineList<MachineJiraImported> = try await send("POST", JiraPaths.import, body: Body(issues: refs, repo: repo, projectId: project), .key(key), accept: [200, 201],
                                                                    wait: Self.writeTimeout)
        return list.items
    }

    /// The ticket, linked. 409 `already_linked_elsewhere`, `has_worktree`.
    public func jiraLink(_ ref: JiraRef, ticket: String) async throws -> MachineTicket {
        try await send("POST", JiraPaths.link(ticket), body: ["key": ref.key, "site": ref.site], wait: Self.writeTimeout)
    }

    public func jiraUnlink(ticket: String) async throws -> MachineTicket { try await send("DELETE", JiraPaths.link(ticket), body: Optional<String>.none, wait: Self.writeTimeout) }

    // MARK: A ticket just imported, as the person left it in the sheet

    /// The import takes no field of the sheet's: what was changed there is edited on the ticket it made,
    /// on the seq it was made at. Its text first, then its plan; a field that already reads so isn't sent.
    public func jiraFinish(ticket id: String, _ edit: JiraImportEdit) async throws -> MachineTicket {
        var ticket = try await detail(ticket: id).task
        let text = edit.text(on: ticket)
        if !text.isEmpty { ticket = try await self.edit(id, text, of: .text, seq: ticket.seq ?? 0) }
        let plan = edit.plan(on: ticket, labels: try await jiraLabels(edit.labels))
        if !plan.isEmpty { ticket = try await self.edit(id, plan, of: .plan, seq: ticket.seq ?? 0) }
        return ticket
    }

    /// The labels' ids by their names, each made that isn't there; none asked, none read.
    private func jiraLabels(_ names: [String]) async throws -> [String] {
        guard !names.isEmpty else { return [] }
        let had = try await planner(PlannerLabel.self)
        var ids: [String] = []
        for name in names {
            if let label = had.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { ids.append(label.id) } else {
                ids.append(try await create(PlannerLabel.self, id: UUID().uuidString.lowercased(), ["name": .string(name)]).id)
            }
        }
        return ids
    }

    /// The issue a person named, on its site: the one named with it, else the only one there is.
    public func jiraRef(_ typed: JiraTyped) async throws -> JiraRef {
        if let site = typed.site { return JiraRef(site: site, key: typed.key) }
        let sites = try await jiraStatus().sites.map(\.site)
        guard sites.count == 1 else { throw JiraSiteNeeded(key: typed.key, sites: sites) }
        return JiraRef(site: sites[0], key: typed.key)
    }

    private static func query(_ parts: [String: String?]) -> [String: String] { parts.compactMapValues { $0 } }
}

/// An issue as a person writes it: "plat-12", "acme.atlassian.net/PLAT-12", or its address in the browser.
public struct JiraTyped: Equatable, Sendable {
    public let site: String?
    public let key: String

    /// Nil for a text that names no issue.
    public init?(_ text: String) {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for scheme in ["https://", "http://"] where rest.lowercased().hasPrefix(scheme) { rest = String(rest.dropFirst(scheme.count)) }
        rest = String(rest.prefix { $0 != "?" && $0 != "#" })
        let parts = rest.split(separator: "/").map(String.init)
        guard let last = parts.last?.uppercased(), last.wholeMatch(of: /[A-Z][A-Z0-9_]*-[0-9]+/) != nil else { return nil }
        key = last
        guard parts.count > 1 else { site = nil; return }
        guard parts[0].contains(".") else { return nil }
        site = parts[0].lowercased()
    }
}

/// A key alone, with no site or several to look on.
public struct JiraSiteNeeded: LocalizedError, Equatable {
    public let key: String
    public let sites: [String]
    public var errorDescription: String? {
        sites.isEmpty ? "The Harness has no Jira site." : "\(key) could be on \(sites.joined(separator: " or ")). Name its site: \(sites[0])/\(key)."
    }
}

/// An issue, named whole: `PLAT-123` can be on two sites.
public struct JiraRef: Codable, Hashable, Sendable {
    /// The site's address, "acme.atlassian.net".
    public let site: String
    public let key: String
    public init(site: String, key: String) { (self.site, self.key) = (site, key) }

    /// "acme.atlassian.net/PLAT-123", the machine's own id for it.
    public var id: String { "\(site)/\(key)" }
    /// Nil for a text that isn't one ("PLAT-123" names no site).
    public init?(id: String) {
        let parts = id.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        self.init(site: parts[0], key: parts[1])
    }
}

/// `settings/jira.repos`' value: where a repository's tickets go.
public struct JiraRepoTarget: Codable, Equatable, Sendable {
    public let site: String
    public let project: String
    public init(site: String, project: String) { (self.site, self.project) = (site, project) }
}

/// One site's last read: one that fails doesn't blank the others, whose items stay as last read.
public struct JiraSiteState: Decodable, Equatable, Sendable, Identifiable {
    public let site: String
    public let error: String?
    public let polledAt: String?
    public var id: String { site }

    enum CodingKeys: String, CodingKey { case site, error, polledAt }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        site = try c.decode(String.self, forKey: .site)
        error = c.lenient(.error)
        polledAt = c.lenient(.polledAt)
    }
}

// MARK: - Sites

/// `GET /jira/status`.
public struct MachineJiraStatus: Decodable, Equatable, Sendable {
    public let configured: Bool
    public let sites: [MachineJiraSite]

    enum CodingKeys: String, CodingKey { case configured, sites }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sites = c.list(.sites)
        configured = c.lenient(.configured) ?? !sites.isEmpty
    }
}

/// A configured site, as it answered last.
public struct MachineJiraSite: Decodable, Equatable, Sendable, Identifiable {
    public struct Identity: Decodable, Equatable, Sendable {
        public let accountId: String
        public let displayName: String
        public let timeZone: String?
        enum CodingKeys: String, CodingKey { case accountId, displayName, timeZone }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            accountId = try c.decode(String.self, forKey: .accountId)
            displayName = c.lenient(.displayName) ?? ""
            timeZone = c.lenient(.timeZone)
        }
    }

    public let site: String
    /// The credential's id.
    public let credential: String?
    public let identity: Identity?
    public let tokenExpiresAt: String?
    public let polledAt: String?
    public let error: String?
    public let problem: MachineCredential.Problem?
    /// Asked again then, after a rate limit or a refused token.
    public let backoffUntil: String?
    public var id: String { site }

    enum CodingKeys: String, CodingKey { case site, credential, identity, tokenExpiresAt, polledAt, error, problem, backoffUntil }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        site = try c.decode(String.self, forKey: .site)
        credential = c.lenient(.credential)
        identity = c.lenient(.identity)
        tokenExpiresAt = c.lenient(.tokenExpiresAt)
        polledAt = c.lenient(.polledAt)
        error = c.lenient(.error)
        problem = c.lenient(.problem)
        backoffUntil = c.lenient(.backoffUntil)
    }
}

/// How a site answered a list: failing, its rows are the ones last read.
public struct MachineJiraRead: Decodable, Equatable, Sendable {
    public let site: String
    public let error: String?
    public let readAt: String?
    public let stale: Bool

    enum CodingKeys: String, CodingKey { case site, error, readAt, stale }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        site = try c.decode(String.self, forKey: .site)
        error = c.lenient(.error)
        readAt = c.lenient(.readAt)
        stale = c.lenient(.stale) ?? false
    }
}

// MARK: - Issues

/// `?view=`.
public enum MachineJiraView: String, Sendable, CaseIterable { case mine, done, reported, watching, recent, intake }

/// What can be done with an issue; a newer machine's is kept by its name.
public struct MachineJiraPage: Decodable, Equatable, Sendable {
    public let issues: [MachineJiraRow]
    public let unreadable: Int
    public let sites: [MachineJiraRead]
    public let cursor: String?

    enum CodingKeys: String, CodingKey { case issues, sites, cursor }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rows = try c.decode(Lossy<MachineJiraRow>.self, forKey: .issues)
        issues = rows.elements
        unreadable = rows.unreadable
        sites = c.list(.sites)
        cursor = c.lenient(.cursor)
    }
}

public struct MachineJiraRow: Decodable, Equatable, Sendable, Identifiable {
    public let ref: JiraRef
    public let url: String
    public let project: String?
    public let summary: String
    public let status: String?
    public let statusCategory: String?
    public let issueType: String?
    public let priority: String?
    /// `yyyy-MM-dd`.
    public let dueAt: String?
    public let labels: [String]
    public let updated: String?
    /// The open ticket linked to it.
    public let taskId: String?
    public let actions: [MachineAction]
    public var id: String { ref.id }

    enum CodingKeys: String, CodingKey { case site, key, url, project, summary, status, statusCategory, issueType, priority, dueAt, labels, updated, taskId, actions }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ref = JiraRef(site: try c.decode(String.self, forKey: .site), key: try c.decode(String.self, forKey: .key))
        url = c.lenient(.url) ?? ""
        project = c.lenient(.project)
        summary = c.lenient(.summary) ?? ""
        status = c.lenient(.status)
        statusCategory = c.lenient(.statusCategory)
        issueType = c.lenient(.issueType)
        priority = c.lenient(.priority)
        dueAt = c.lenient(.dueAt)
        labels = c.list(.labels)
        updated = c.lenient(.updated)
        taskId = c.lenient(.taskId)
        actions = c.list(.actions)
    }

    /// Why it can't be done now, in the machine's words; nil when it can, or when the machine says nothing of it.
    public func reason(_ action: String) -> String? { actions.first { $0.id == action }?.reason }
}

/// One issue with its comments.
public struct MachineJiraIssue: Decodable, Equatable, Sendable {
    public let row: MachineJiraRow
    /// Markdown.
    public let description: String
    /// Oldest first.
    public let comments: [MachineJiraComment]

    enum CodingKeys: String, CodingKey { case description, comments }
    public init(from decoder: Decoder) throws {
        row = try MachineJiraRow(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        description = c.lenient(.description) ?? ""
        comments = c.list(.comments)
    }
}

public struct MachineJiraComment: Decodable, Equatable, Sendable {
    public let id: String?
    public let author: String
    public let authorId: String?
    /// Markdown.
    public let body: String
    public let created: String

    enum CodingKeys: String, CodingKey { case id, author, authorId, body, created }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        body = try c.decode(String.self, forKey: .body)
        id = c.lenient(.id)
        author = c.lenient(.author) ?? "someone"
        authorId = c.lenient(.authorId)
        created = c.lenient(.created) ?? ""
    }
}

/// What a search finds.
public struct MachineJiraHit: Decodable, Equatable, Sendable {
    public let key: String
    public let summary: String
    public let status: String?
    public let issueType: String?
    public let url: String
    /// Nil from a machine with one site, as it was before sites.
    public let site: String?

    enum CodingKeys: String, CodingKey { case key, summary, status, issueType, url, site }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        summary = c.lenient(.summary) ?? ""
        status = c.lenient(.status)
        issueType = c.lenient(.issueType)
        url = c.lenient(.url) ?? ""
        site = c.lenient(.site) ?? URL(string: url)?.host()
    }
}

public struct MachineJiraPosted: Decodable, Equatable, Sendable {
    public let id: String?
    public let url: String?
}

/// A field of a transition's screen, or of the site.
public struct MachineJiraField: Decodable, Equatable, Sendable, Identifiable {
    public struct Option: Decodable, Equatable, Sendable, Identifiable { public let id: String; public let name: String }

    public let id: String
    public let name: String
    public let required: Bool
    /// Jira fills it in when it is left out.
    public let hasDefault: Bool
    public let type: String
    public let allowed: [Option]?

    enum CodingKeys: String, CodingKey { case id, name, required, hasDefault, type, allowed }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = c.lenient(.name) ?? id
        required = c.lenient(.required) ?? false
        hasDefault = c.lenient(.hasDefault) ?? false
        type = c.lenient(.type) ?? ""
        allowed = c.lenient(Lossy<Option>.self, .allowed)?.elements
    }

    /// A value must be given before the move can be sent.
    public var asks: Bool { required && !hasDefault }
    /// Luna can give it one: from its list, or as text. A person, an array and the rest are Jira's own screen's.
    public var canFill: Bool { allowed != nil && type != "array" || ["string", "number", "date"].contains(type) }
}

/// A transition the issue can take now.
public struct MachineJiraTransition: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    /// The status it leads to.
    public let to: MachineJiraStatusName
    public let fields: [MachineJiraField]

    enum CodingKeys: String, CodingKey { case id, name, to, fields }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = c.lenient(.name) ?? ""
        to = try c.decode(MachineJiraStatusName.self, forKey: .to)
        fields = c.list(.fields)
    }

    public var asked: [MachineJiraField] { fields.filter(\.asks) }
    /// A field Luna can't give a value: the move is Jira's own to make.
    public var unfillable: MachineJiraField? { asked.first { !$0.canFill } }
}

public struct MachineJiraStatusName: Decodable, Equatable, Hashable, Sendable {
    public let name: String
    /// `new`, `indeterminate` or `done`.
    public let category: String?
    enum CodingKeys: String, CodingKey { case name, category }
    public init(name: String, category: String? = nil) { (self.name, self.category) = (name, category) }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        category = c.lenient(.category)
    }
}

/// A repo's Jira site and project, from `GET /jira/mapping` (the rest of its row is not read here).
public struct MachineJiraRepoMap: Decodable, Equatable, Sendable {
    /// "github.com/owner/name".
    public let repo: String
    public let site: String?
    public let project: String?
    enum CodingKeys: String, CodingKey { case repo, site, project }
    public init(repo: String, site: String?, project: String?) { (self.repo, self.site, self.project) = (repo, site, project) }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        repo = try c.decode(String.self, forKey: .repo)
        site = c.lenient(.site)
        project = c.lenient(.project)
    }
}

/// `GET /jira/projects`: the projects, beside how each site answered (not read here).
struct MachineJiraProjects: Decodable, Sendable {
    let projects: [MachineJiraProject]
    enum CodingKeys: String, CodingKey { case projects }
    init(from decoder: Decoder) throws { projects = try decoder.container(keyedBy: CodingKeys.self).list(.projects) }
}

public struct MachineJiraProject: Decodable, Equatable, Sendable, Identifiable {
    public let site: String
    public let key: String
    public let name: String
    public var id: String { "\(site)/\(key)" }
    enum CodingKeys: String, CodingKey { case site, key, name }
    public init(site: String, key: String, name: String) { (self.site, self.key, self.name) = (site, key, name) }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        site = try c.decode(String.self, forKey: .site)
        key = try c.decode(String.self, forKey: .key)
        name = c.lenient(.name) ?? key
    }
}

public struct MachineJiraIssueType: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let subtask: Bool
    enum CodingKeys: String, CodingKey { case id, name, subtask }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = c.lenient(.name) ?? id
        subtask = c.lenient(.subtask) ?? false
    }
}

/// `POST /jira/issues`. It names its site: there is no default one.
public struct MachineJiraNewIssue: Encodable, Equatable, Sendable {
    public let site, project, issueType, summary, description: String
    public init(site: String, project: String, issueType: String, summary: String, description: String) {
        (self.site, self.project, self.issueType, self.summary, self.description) = (site, project, issueType, summary, description)
    }
}

/// What an import came to for one issue.
public struct MachineJiraImported: Decodable, Equatable, Sendable {
    public let ref: JiraRef
    public let taskId: String?
    /// False: an open ticket already held it.
    public let created: Bool
    /// Why there is no ticket, in the machine's words.
    public let message: String?

    enum CodingKeys: String, CodingKey { case site, key, ok, taskId, created, message, error }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ref = JiraRef(site: try c.decode(String.self, forKey: .site), key: try c.decode(String.self, forKey: .key))
        taskId = try c.decode(Bool.self, forKey: .ok) ? try c.decode(String.self, forKey: .taskId) : nil
        created = c.lenient(.created) ?? false
        message = taskId == nil ? c.lenient(.message) ?? c.lenient(.error) ?? "" : nil
    }
}

// MARK: - Import

/// What the Import sheet's fields say; a nil one is left as the machine has it.
public struct JiraImportEdit: Equatable, Sendable {
    public var title: String
    public var description: String
    public var criteria: [String]
    public var projectId: String?
    public var labels: [String] = []
    /// An ISO 8601 time.
    public var dueAt: String?
    public var manualPriority: TicketPlan.Priority = .none
    public var estimateMinutes: Int?
    public init(title: String, description: String, criteria: [String]) { (self.title, self.description, self.criteria) = (title, description, criteria) }

    func text(on ticket: MachineTicket) -> [String: WireValue] {
        var out: [String: WireValue] = [:]
        if title != ticket.title { out["title"] = .string(title) }
        if description != ticket.description ?? "" { out["description"] = .string(description) }
        if criteria != ticket.criteria { out["criteria"] = .array(criteria.map(WireValue.string)) }
        return out
    }

    func plan(on ticket: MachineTicket, labels ids: [String]) -> [String: WireValue] {
        var out: [String: WireValue] = [:]
        if let projectId, projectId != ticket.plan.projectId { out["projectId"] = .string(projectId) }
        if !ids.isEmpty, Set(ids) != Set(ticket.plan.labels) { out["labels"] = .array(ids.map(WireValue.string)) }
        if let dueAt, dueAt != ticket.plan.dueAt { out["dueAt"] = .string(dueAt) }
        if manualPriority != .none, manualPriority != ticket.plan.manualPriority { out["manualPriority"] = .string(manualPriority.rawValue) }
        if let estimateMinutes, estimateMinutes != ticket.plan.estimateMinutes { out["estimateMinutes"] = .int(estimateMinutes) }
        return out
    }
}
