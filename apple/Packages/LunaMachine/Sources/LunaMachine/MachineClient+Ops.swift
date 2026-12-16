import Foundation

// The machine's own work (contract: "Jobs", "Logs and artifacts"): jobs, run logs, artifacts, the floor,
// backlog, tickets, compliance, economy, repos, the pool. Paths and wire types; the calls are the ops
// domain's to add here. `/floor`'s body is frozen by the backend's B7.

extension MachineClient {
    public enum OpsPaths {
        public static let jobs = MachinePath("jobs")
        /// `DELETE` asks it to stop.
        public static func job(_ id: String) -> MachinePath { MachinePath("jobs", id) }
        /// `?from=&limit=`.
        public static func log(task: String, run: String) -> MachinePath { MachinePath("tasks", task, "runs", run, "log") }
        /// An event stream of its own (`serverEvents`), resumed by `Last-Event-ID`.
        public static func logStream(task: String, run: String) -> MachinePath { log(task: task, run: run).appending("stream") }
        /// Bytes (`bytes`), whole or a `Range` of them.
        public static func artifact(task: String, _ id: String) -> MachinePath { MachinePath("tasks", task, "artifacts", id) }
        public static let floor = MachinePath("floor")
        public static let engines = MachinePath("engines")
        public static let slots = MachinePath("slots")
        public static let drain = MachinePath("drain")
        public static let repos = MachinePath("repos")
        public static let approveBase = MachinePath("repos", "base", "approve")
        public static let backlog = MachinePath("backlog")
        public static func backlogItem(_ id: String, _ action: String) -> MachinePath { MachinePath("backlog", id, action) }
        public static let tickets = MachinePath("tickets")
        public static func ticket(_ key: String, _ action: String) -> MachinePath { MachinePath("tickets", key, action) }
        public static let economy = MachinePath("economy")
        public static func dropFact(_ id: String) -> MachinePath { MachinePath("economy", "facts", id, "drop") }
        public static let approveMask = MachinePath("economy", "mask", "approve")
        public static let restoreMask = MachinePath("economy", "mask", "restore")
    }
}

public struct MachineJob: Decodable, Equatable, Sendable, Identifiable {
    public enum Kind: String, LenientEnum, CaseIterable {
        case releaseNotes = "release_notes", changeEvidence = "change_evidence", statusReport = "status_report", accessReview = "access_review"
        case designSpec = "design_spec", designAudit = "design_audit", economyImport = "economy_import", dockerCleanup = "docker_cleanup", unknown
    }
    public enum State: String, LenientEnum, CaseIterable { case queued, running, done, failed, cancelled, unknown }

    public let id: String
    public let kind: Kind
    public let state: State
    public let startedAt: String?
    public let finishedAt: String?
    /// Why it failed, in the machine's words.
    public let error: String?
    /// Its route's answer, when it is done.
    public let result: WireValue?

    enum CodingKeys: String, CodingKey { case id, kind, state, startedAt, finishedAt, error, result }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = c.lenient(.kind) ?? .unknown
        state = c.lenient(.state) ?? .unknown
        startedAt = c.lenient(.startedAt)
        finishedAt = c.lenient(.finishedAt)
        error = c.lenient(String.self, .error) ?? c.lenient(Problem.self, .error)?.message
        result = c.lenient(.result)
    }

    /// The machine's `{ error, message }`.
    private struct Problem: Decodable { let message: String }

    public var isOver: Bool { [.done, .failed, .cancelled].contains(state) }
}

/// `POST /jobs`: `input` is the body of the route of the same name, with `repo` in place of a path.
public struct MachineJobRequest: Encodable, Equatable, Sendable {
    public let kind: MachineJob.Kind
    public let input: [String: WireValue]
    public init(kind: MachineJob.Kind, input: [String: WireValue]) { (self.kind, self.input) = (kind, input) }
}

public struct RunLogLine: Decodable, Equatable, Sendable, Identifiable {
    public let n: Int
    public let at: String?
    public let text: String
    public var id: Int { n }

    enum CodingKeys: String, CodingKey { case n, at, text }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        n = try c.decode(Int.self, forKey: .n)
        at = c.lenient(.at)
        text = try c.decode(String.self, forKey: .text)
    }
}

/// A page of a run's log. `next` is nil at the end of a run that ended.
public struct RunLogPage: Decodable, Equatable, Sendable {
    public let lines: [RunLogLine]
    public let next: Int?

    enum CodingKeys: String, CodingKey { case lines, next }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lines = c.list(.lines)
        next = c.lenient(.next)
    }
}

/// What a run left. `href` is under the machine's address and needs its token: it is fetched by the
/// client (`bytes`), never opened as a link.
public struct MachineArtifact: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let href: String?

    enum CodingKeys: String, CodingKey { case id, name, href }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        href = c.lenient(.href)
    }
}
