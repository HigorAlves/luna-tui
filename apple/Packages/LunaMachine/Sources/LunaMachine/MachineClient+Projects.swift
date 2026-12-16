import Foundation

// Projects and their settings (the program's projects contract, frozen for wave 1): a project is one
// GitHub repository; its settings are luna.yaml's keys, kept in the machine's database. No host path on
// the wire; a secret goes in and is never read back.

extension MachineClient {
    public enum ProjectPaths {
        public static let projects = MachinePath("projects")
        public static func project(_ id: String) -> MachinePath { MachinePath("projects", id) }
        public static func settings(_ id: String) -> MachinePath { project(id).appending("settings") }
        public static func check(_ id: String) -> MachinePath { settings(id).appending("check") }
        public static func importFile(_ id: String) -> MachinePath { settings(id).appending("import") }
        public static func reset(_ id: String) -> MachinePath { settings(id).appending("reset") }
        public static func secret(_ id: String, _ name: String) -> MachinePath { project(id).appending("secrets", name) }
    }

    public func projects() async throws -> [MachineProject] {
        let answer: ProjectList = try await send("GET", ProjectPaths.projects)
        return answer.projects
    }

    /// Links a repository the machine sees, or clones it. `key` names the request across its retries.
    public func addProject(repo: String, clone: Bool, key: String) async throws -> MachineProject {
        try await send("POST", ProjectPaths.projects, body: NewProject(repo: repo, clone: clone ? true : nil), .key(key), accept: [201], wait: Self.writeTimeout)
    }

    /// The project's own fields, on its `rev`; 409 `stale_rev` with `current` when it moved.
    public func patchProject(_ id: String, _ patch: MachineProjectPatch, rev: Int) async throws -> MachineProject {
        try await send("PATCH", ProjectPaths.project(id), body: patch, .ifMatch(rev), wait: Self.writeTimeout)
    }

    public func projectSettings(_ id: String) async throws -> ProjectSettingsRead { try await send("GET", ProjectPaths.settings(id)) }

    /// An RFC 7396 merge patch over the settings' `values`, on their `rev`. What the machine refuses as
    /// invalid comes back as its issues, by path; a stale rev is a `MachineError` with `current`.
    public func patchProjectSettings(_ id: String, _ patch: [String: WireValue], rev: Int) async throws -> ProjectSettingsWrite {
        let answer: ProjectSettingsAnswer = try await send("PATCH", ProjectPaths.settings(id), body: patch, .ifMatch(rev), accept: [200, 422], wait: Self.writeTimeout)
        return try answer.write(status: 422)
    }

    /// What the machine says of `values`, saving nothing.
    public func checkProjectSettings(_ id: String, values: [String: WireValue]) async throws -> ProjectSettingsCheck {
        try await send("POST", ProjectPaths.check(id), body: ["values": WireValue.object(values)], wait: Self.writeTimeout)
    }

    /// Reads the repository's luna.yaml again; 404 `no_file` when it has none.
    public func importProjectSettings(_ id: String) async throws -> ProjectSettingsRead {
        try await send("POST", ProjectPaths.importFile(id), body: [String: String](), wait: Self.writeTimeout)
    }

    /// Every value goes: the machine's defaults apply.
    public func resetProjectSettings(_ id: String) async throws -> ProjectSettingsRead {
        try await send("POST", ProjectPaths.reset(id), body: [String: String](), wait: Self.writeTimeout)
    }

    /// Write-only: the value goes to the machine's credential store and is never answered.
    public func setProjectSecret(_ id: String, name: String, value: ProjectSecretValue) async throws {
        try await perform("PUT", ProjectPaths.secret(id, name), body: value, wait: Self.writeTimeout)
    }

    public func removeProjectSecret(_ id: String, name: String) async throws {
        try await perform("DELETE", ProjectPaths.secret(id, name), wait: Self.writeTimeout)
    }

    private struct ProjectList: Decodable {
        let projects: [MachineProject]
        enum CodingKeys: String, CodingKey { case projects }
        init(from decoder: Decoder) throws { projects = try decoder.container(keyedBy: CodingKeys.self).list(.projects) }
    }

    private struct NewProject: Encodable {
        let repo: String
        let clone: Bool?
    }
}

/// One repository the machine knows: its project fields, where it is checked out (never a path), its settings'
/// source and what stops it.
public struct MachineProject: Decodable, Equatable, Sendable, Identifiable {
    public struct Checkout: Equatable, Sendable {
        public let linked: Bool
        public let cloned: Bool
        public init(linked: Bool, cloned: Bool) { (self.linked, self.cloned) = (linked, cloned) }
    }
    public enum Source: String, LenientEnum { case imported, setup, person, none, unknown }
    public struct SettingsFacts: Equatable, Sendable {
        public let rev: Int
        public let source: Source
        public let importedAt: String?
        public init(rev: Int, source: Source, importedAt: String?) { (self.rev, self.source, self.importedAt) = (rev, source, importedAt) }
    }
    public struct Problem: Decodable, Equatable, Sendable {
        public let code: String
        public let message: String
    }

    public let id: String
    /// "github.com/owner/name".
    public let repo: String
    /// "owner/name".
    public let slug: String
    public let name: String
    public let prefix: String?
    public let hue: Double?
    public let recipeId: String?
    /// The project fields' rev, for `PATCH /projects/{id}`.
    public let rev: Int
    public let checkout: Checkout
    public let settings: SettingsFacts
    public let problems: [Problem]
    /// Off, the machine starts no new work for it (no intake, no automatic run, no PR watch); its tickets stay. A machine
    /// that doesn't say: on.
    public let active: Bool

    enum CodingKeys: String, CodingKey { case id, repo, slug, name, prefix, hue, recipeId, rev, checkout, settings, problems, active }
    private enum CheckoutKeys: String, CodingKey { case linked, cloned }
    private enum SettingsKeys: String, CodingKey { case rev, source, importedAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        repo = try c.decode(String.self, forKey: .repo)
        let parts = repo.split(separator: "/").map(String.init)
        slug = c.lenient(.slug) ?? parts.suffix(2).joined(separator: "/")
        name = c.lenient(.name) ?? parts.last ?? repo
        prefix = c.lenient(.prefix)
        hue = c.lenient(.hue)
        recipeId = c.lenient(.recipeId)
        rev = c.lenient(.rev) ?? 0
        if let o = try? c.nestedContainer(keyedBy: CheckoutKeys.self, forKey: .checkout) {
            checkout = Checkout(linked: o.lenient(.linked) ?? false, cloned: o.lenient(.cloned) ?? false)
        } else {
            checkout = Checkout(linked: false, cloned: false)
        }
        if let s = try? c.nestedContainer(keyedBy: SettingsKeys.self, forKey: .settings) {
            settings = SettingsFacts(rev: s.lenient(.rev) ?? 0, source: s.lenient(.source) ?? .unknown, importedAt: s.lenient(.importedAt))
        } else {
            settings = SettingsFacts(rev: 0, source: .none, importedAt: nil)
        }
        problems = c.list(.problems)
        active = c.lenient(.active) ?? true
    }
}

/// `PATCH /projects/{id}`: only the fields named; nil leaves one as it is.
public struct MachineProjectPatch: Encodable, Equatable, Sendable {
    public var name: String?
    /// `.some(nil)` takes the prefix away.
    public var prefix: String??
    public var hue: Double??
    public var recipeId: String??
    /// Switched on or off.
    public var active: Bool?

    public init(name: String? = nil, prefix: String?? = nil, hue: Double?? = nil, recipeId: String?? = nil, active: Bool? = nil) {
        self.name = name
        self.prefix = prefix
        self.hue = hue
        self.recipeId = recipeId
        self.active = active
    }

    public var isEmpty: Bool { name == nil && prefix == nil && hue == nil && recipeId == nil && active == nil }

    private enum CodingKeys: String, CodingKey { case name, prefix, hue, recipeId, active }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(name, forKey: .name)
        if let prefix { try c.encode(prefix, forKey: .prefix) }
        if let hue { try c.encode(hue, forKey: .hue) }
        if let recipeId { try c.encode(recipeId, forKey: .recipeId) }
        try c.encodeIfPresent(active, forKey: .active)
    }
}

/// `GET /projects/{id}/settings`: what was set (`values`), what applies (`effective`: defaults + values,
/// the sandbox clamped by the machine) and each secret's name and whether it is set, never its value.
public struct ProjectSettingsRead: Decodable, Equatable, Sendable {
    public struct Secret: Decodable, Equatable, Sendable, Identifiable {
        public let name: String
        public let isSet: Bool
        public var id: String { name }
        enum CodingKeys: String, CodingKey { case name, set }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            isSet = c.lenient(.set) ?? false
        }
    }

    public let rev: Int
    public let source: MachineProject.Source
    public let importedAt: String?
    public let values: ProjectSettings
    public let effective: ProjectSettings
    public let secrets: [Secret]

    enum CodingKeys: String, CodingKey { case rev, source, importedAt, values, effective, secrets }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rev = try c.decode(Int.self, forKey: .rev)
        source = c.lenient(.source) ?? .unknown
        importedAt = c.lenient(.importedAt)
        values = ProjectSettings(values: c.lenient([String: WireValue].self, .values) ?? [:])
        effective = ProjectSettings(values: c.lenient([String: WireValue].self, .effective) ?? [:])
        secrets = c.list(.secrets)
    }
}

/// What the machine said of settings it was given: by path ("checks", "0", "run").
public struct ProjectSettingsIssue: Decodable, Equatable, Sendable, Hashable {
    public let path: [String]
    public let message: String

    public init(path: [String], message: String) { (self.path, self.message) = (path, message) }

    enum CodingKeys: String, CodingKey { case path, message }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // zod writes an array index as a number.
        path = (c.lenient([WireValue].self, .path) ?? []).map { part in
            switch part {
            case .string(let s): s
            case .int(let n): String(n)
            default: part.number.map { String(Int($0)) } ?? "?"
            }
        }
        message = c.lenient(.message) ?? ""
    }

    /// "checks › 0 › run", or "the settings" for one about the whole.
    public var place: String { path.isEmpty ? "the settings" : path.joined(separator: " › ") }
}

/// `POST /projects/{id}/settings/check`.
public struct ProjectSettingsCheck: Decodable, Equatable, Sendable {
    public let ok: Bool
    public let issues: [ProjectSettingsIssue]
    enum CodingKeys: String, CodingKey { case ok, issues }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        issues = c.list(.issues)
        ok = c.lenient(.ok) ?? issues.isEmpty
    }
}

/// A PATCH of settings: saved, or refused as invalid with its issues.
public enum ProjectSettingsWrite: Equatable, Sendable {
    case saved(ProjectSettingsRead)
    case invalid([ProjectSettingsIssue])
}

/// A secret's value as it goes: printed, it says nothing of itself.
public struct ProjectSecretValue: Encodable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let value: String
    public init(_ value: String) { self.value = value }
    public var description: String { "secret" }
    public var debugDescription: String { description }
    public var customMirror: Swift.Mirror { Swift.Mirror(reflecting: description) }
    private enum CodingKeys: String, CodingKey { case value }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(value, forKey: .value)
    }
}

/// The settings PATCH's answer, 200 or 422, before it is told apart.
private struct ProjectSettingsAnswer: Decodable {
    let read: ProjectSettingsRead?
    let error: String?
    let message: String?
    let issues: [ProjectSettingsIssue]

    enum CodingKeys: String, CodingKey { case error, message, issues }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        error = c.lenient(.error)
        message = c.lenient(.message)
        issues = c.list(.issues)
        read = error == nil ? try ProjectSettingsRead(from: decoder) : nil
    }

    func write(status: Int) throws -> ProjectSettingsWrite {
        if let read { return .saved(read) }
        if error == "invalid" { return .invalid(issues) }
        throw MachineError.api(status: status, code: error ?? "http_\(status)", message: message ?? "The Harness refused the settings.")
    }
}
