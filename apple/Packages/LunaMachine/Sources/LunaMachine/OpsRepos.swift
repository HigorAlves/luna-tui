import Foundation

/// A repository the machine knows (`GET /repos`): its sandbox image and its code graph.
public struct RepoHealth: Decodable, Equatable, Sendable, Identifiable {
    /// A base image, or a Dockerfile as it stands, that nobody approved yet.
    public struct Pending: Hashable, Sendable {
        /// What the machine takes as the base to approve: exactly this.
        public let key: String
        public let label: String
        public let isBase: Bool
        /// Another one was approved before.
        public let changed: Bool
        public var warning: String { isBase ? "It runs with the stage's credential" : "Its build runs with network access" }
    }
    private struct Image: Decodable {
        struct Dockerfile: Decodable { let path: String; let key: String; let changed: Bool? }
        let inUse, base, builtAt, lastFailure, pendingBase: String?
        let pendingDockerfile: Dockerfile?
        enum CodingKeys: String, CodingKey { case inUse, base, builtAt, lastFailure, pendingBase, pendingDockerfile }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            inUse = c.lenient(.inUse)
            base = c.lenient(.base)
            builtAt = c.lenient(.builtAt)
            lastFailure = c.lenient(.lastFailure)
            pendingBase = c.lenient(.pendingBase)
            pendingDockerfile = c.lenient(.pendingDockerfile)
        }
    }
    private struct Graph: Decodable {
        let on, building: Bool?
        let commit, builtAt, lastFailure: String?
        let behind: Int?
        enum CodingKeys: String, CodingKey { case on, building, commit, builtAt, lastFailure, behind }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            on = c.lenient(.on)
            building = c.lenient(.building)
            commit = c.lenient(.commit)
            builtAt = c.lenient(.builtAt)
            lastFailure = c.lenient(.lastFailure)
            behind = c.lenient(.behind)
        }
    }

    public let repo: OpsRepo
    public let pending: Pending?
    /// What the machine's policy dropped of the repository's choices, and what it did instead.
    public let bounds, notes: [String]
    /// Its status, queue, last runs and week; nil from a machine that doesn't send them.
    public let activity: RepoActivity?
    private let image: Image
    private let graph: Graph
    public var id: String { repo.raw }
    public static func == (a: RepoHealth, b: RepoHealth) -> Bool {
        a.repo == b.repo && a.pending == b.pending && a.bounds == b.bounds && a.notes == b.notes && a.facts == b.facts && a.activity == b.activity
    }
    private var facts: [String?] {
        [image.inUse, image.base, image.builtAt, image.lastFailure, graph.on.map(String.init), graph.building.map(String.init), graph.commit, graph.builtAt, graph.lastFailure, graph.behind.map(String.init)]
    }

    enum CodingKeys: String, CodingKey { case repo, image, graph, bounds, notes, activity }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        repo = try c.decode(OpsRepo.self, forKey: .repo)
        image = try c.decode(Image.self, forKey: .image)
        graph = try c.decode(Graph.self, forKey: .graph)
        bounds = c.list(String.self, .bounds).map { OpsText.line($0) }
        notes = c.list(String.self, .notes).map { OpsText.line($0) }
        activity = c.lenient(.activity)
        if let base = image.pendingBase {
            pending = Pending(key: base, label: OpsText.line(base), isBase: true, changed: false)
        } else {
            pending = image.pendingDockerfile.map { d in
                let hex = d.key.replacingOccurrences(of: "dockerfile=sha256:", with: "")
                return Pending(key: d.key, label: "\(OpsText.line(d.path)) sha256:\(OpsText.line(String(hex.prefix(12))))", isBase: false, changed: d.changed ?? false)
            }
        }
    }

    public var failed: Bool { image.lastFailure != nil || graph.lastFailure != nil }

    /// "The Harness's", or "Own, on ghcr.io/acme/base:1 · built 2 d ago".
    public func imageLine(age: (String) -> String?) -> String {
        ([image.base.map { "Own, on \(OpsText.line($0, max: 80))" } ?? "The Harness's", image.builtAt.flatMap(age).map { "built \($0) ago" },
          image.lastFailure.map { "build failed: \(OpsText.line($0, max: 160))" }] as [String?]).compactMap { $0 }.joined(separator: " · ")
    }

    /// "Off", or "abcdef0 · 3 behind · built 2 d ago".
    public func graphLine(age: (String) -> String?) -> String {
        guard graph.on == true else { return "Off" }
        return ([graph.commit.map { OpsText.line(String($0.prefix(7))) } ?? "None yet", graph.behind.map { "\($0) behind" }, graph.builtAt.flatMap(age).map { "built \($0) ago" },
                 graph.building == true ? "building" : nil, graph.lastFailure.map { "failed: \(OpsText.line($0, max: 160))" }] as [String?]).compactMap { $0 }.joined(separator: " · ")
    }
}

/// How the machine reads a `luna.yaml`'s text.
public struct ConfigCheck: Decodable, Equatable, Sendable {
    public struct Line: Equatable, Sendable, Identifiable {
        public let text: String
        public let isProblem: Bool
        public var id: String { text }
    }
    public let ok: Bool
    public let lines: [Line]
    enum CodingKeys: String, CodingKey { case ok, problems, warnings, unknownKeys }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decode(Bool.self, forKey: .ok)
        lines = c.list(String.self, .problems).map { Line(text: OpsText.line($0), isProblem: true) }
            + c.list(String.self, .warnings).map { Line(text: OpsText.line($0), isProblem: false) }
            + c.list(String.self, .unknownKeys).map { Line(text: "\(OpsText.line($0)) is not a key the Harness reads", isProblem: false) }
    }
}

/// A proof of a repository's `luna.yaml` in a throwaway clone.
public struct ConfigProof: Decodable, Equatable, Sendable, Identifiable {
    public enum State: String, LenientEnum { case running, done, failed, unknown }
    public struct Check: Decodable, Equatable, Sendable, Identifiable {
        public let name, cmd, tail: String
        public let ok: Bool
        public var id: String { name }
        enum CodingKeys: String, CodingKey { case name, cmd, ok, tail }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = OpsText.line(try c.decode(String.self, forKey: .name))
            cmd = OpsText.line(c.lenient(.cmd) ?? "")
            ok = c.lenient(.ok) ?? false
            tail = OpsText.block(c.lenient(.tail) ?? "")
        }
    }
    private struct App: Decodable, Equatable { let ok: Bool; let reason: String? }
    private struct Proof: Decodable {
        let proof: [Check]
        let app: App?
        let refused: [String]
        enum CodingKeys: String, CodingKey { case proof, app, refused }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            proof = c.list(.proof)
            app = c.lenient(.app)
            refused = c.list(.refused)
        }
    }

    public let id: String
    public let state: State
    public let error: String?
    public let check: ConfigCheck?
    public let checks: [Check]
    public let appReason: String?
    private let app: Bool?
    public let refused: [String]
    public let suggestedAllow: [String]

    enum CodingKeys: String, CodingKey { case id, state, error, check, proof, suggestedAllow }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        state = c.lenient(.state) ?? .unknown
        error = c.lenient(String.self, .error).map { OpsText.line($0) }
        check = c.lenient(.check)
        let proof: Proof? = c.lenient(.proof)
        checks = proof?.proof ?? []
        app = proof?.app?.ok
        appReason = proof?.app?.reason.map { OpsText.line($0) }
        refused = (proof?.refused ?? []).map { OpsText.line($0, max: 120) }
        suggestedAllow = c.list(String.self, .suggestedAllow).map { OpsText.line($0, max: 120) }
    }

    public var isRunning: Bool { state == .running }

    public var summary: String {
        switch state {
        case .running: return "Proving in a throwaway clone…"
        case .failed: return error ?? "It couldn't be proved."
        case .done, .unknown:
            if check?.ok == false { return "The file isn't valid" }
            let passed = checks.filter(\.ok).count
            return "\(passed) of \(OpsText.count(checks.count, "check")) passed" + (app.map { $0 ? " · the app started" : " · the app didn't start" } ?? "")
        }
    }
}

/// What the machine would change of a repository's engines; with any, the card that waits with the new file.
public struct ConfigProposal: Decodable, Equatable, Sendable {
    private struct Change: Decodable {
        struct Move: Decodable { let from: String?; let to: String? }
        let pack: String
        let engine, effort: Move?
        let why: String?
        enum CodingKeys: String, CodingKey { case pack, engine, effort, why }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            pack = try c.decode(String.self, forKey: .pack)
            engine = c.lenient(.engine)
            effort = c.lenient(.effort)
            why = c.lenient(.why)
        }
        var line: String {
            func move(_ m: Move?) -> String? { m.flatMap { m in m.to.map { (m.from.map { "\($0) to " } ?? "to ") + $0 } } }
            return OpsText.line("\(OpsText.words(pack)): " + [move(engine), move(effort).map { "effort \($0)" }, why].compactMap { $0 }.joined(separator: " · "))
        }
    }
    private struct Skipped: Decodable { let pack: String; let reason: String }
    public let lines: [String]
    public let skipped: [String]
    public let taskId: String?
    enum CodingKeys: String, CodingKey { case changes, taskId, skipped }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lines = c.list(Change.self, .changes).map(\.line)
        skipped = c.list(Skipped.self, .skipped).map { OpsText.line("\(OpsText.words($0.pack)): \($0.reason)") }
        taskId = c.lenient(.taskId)
    }
}

extension MachineClient {
    public enum RepoPaths {
        public static let setup = OpsPaths.repos.appending("setup")
        public static let check = OpsPaths.repos.appending("config", "check")
        public static let prove = OpsPaths.repos.appending("config", "prove")
        public static func proof(_ id: String) -> MachinePath { prove.appending(id) }
        public static let proposals = OpsPaths.repos.appending("proposals")
    }

    public func opsRepos() async throws -> [RepoHealth] {
        let list: Lossy<RepoHealth> = try await send("GET", OpsPaths.repos)
        return list.elements
    }
    /// Exactly the base the repository names now; another is refused.
    public func approveBase(_ repo: OpsRepo, base: String) async throws {
        try await perform("POST", OpsPaths.approveBase, body: ["repo": repo.raw, "base": base], wait: Self.writeTimeout)
    }
    /// A setup-only card, started at once: its gate is the proposed `luna.yaml`. The card's id.
    public func setUpRepo(_ repo: OpsRepo) async throws -> String {
        struct Made: Decodable { let id: String }
        let made: Made = try await send("POST", RepoPaths.setup, body: repo.body(folderKey: "repoPath"), accept: [200, 201], wait: Self.writeTimeout)
        return made.id
    }
    /// Writes nothing.
    public func checkConfig(_ text: String) async throws -> ConfigCheck { try await send("POST", RepoPaths.check, body: ["text": text]) }
    public func proveConfig(_ repo: OpsRepo) async throws -> ConfigProof {
        try await send("POST", RepoPaths.prove, body: repo.body(folderKey: "repoPath"), accept: [200, 202], wait: Self.writeTimeout)
    }
    public func configProof(_ id: String) async throws -> ConfigProof { try await send("GET", RepoPaths.proof(id)) }
    /// `candidates`: a pack's scorecard rows by pack, as the evals print them.
    public func proposeConfig(_ repo: OpsRepo, candidates: WireValue) async throws -> ConfigProposal {
        try await send("POST", RepoPaths.proposals, body: ["repo": .string(repo.raw), "candidates": candidates] as [String: WireValue], wait: Self.writeTimeout)
    }
}
