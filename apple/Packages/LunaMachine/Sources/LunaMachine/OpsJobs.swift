import Foundation

// Work the machine does for minutes: a job on `/jobs` (contract), or, on a machine without it, the route of
// the same name, held open.

extension MachineJob.Kind {
    /// The synchronous route that does the same.
    public var route: MachinePath? {
        switch self {
        case .releaseNotes: MachinePath("compliance", "release-notes")
        case .changeEvidence: MachinePath("compliance", "evidence", "run")
        case .statusReport: MachinePath("compliance", "status", "run")
        case .accessReview: MachinePath("compliance", "access", "run")
        case .designSpec: MachinePath("design", "spec")
        case .designAudit: MachinePath("design", "audit")
        case .economyImport: MachinePath("economy", "import")
        // Started at `/docker/cleanup` only: it has no route that waits for its answer.
        case .dockerCleanup, .unknown: nil
        }
    }

    public var title: String {
        switch self {
        case .releaseNotes: "Release notes"
        case .changeEvidence: "Change evidence"
        case .statusReport: "Status report"
        case .accessReview: "Access review"
        case .designSpec: "Design spec"
        case .designAudit: "Accessibility audit"
        case .economyImport: "Import of past runs"
        case .dockerCleanup: "Docker cleanup"
        case .unknown: "Job"
        }
    }
}

extension MachineClient {
    /// Nil when the machine has no `/jobs`. The key names this one start, so a retry isn't a second.
    public func startJob(_ request: MachineJobRequest, key: String) async throws -> MachineJob? {
        do { return try await send("POST", OpsPaths.jobs, body: request, .key(key), accept: [200, 202]) }
        catch MachineError.api(404, _, _, _) { return nil }
    }

    public func job(_ id: String) async throws -> MachineJob { try await send("GET", OpsPaths.job(id)) }

    /// The last day's; nil when the machine has no `/jobs`.
    public func jobs() async throws -> [MachineJob]? {
        struct Answer: Decodable {
            let jobs: [MachineJob]
            private struct Keyed: Decodable { let jobs: Lossy<MachineJob> }
            init(from decoder: Decoder) throws {
                jobs = try (try? Keyed(from: decoder))?.jobs.elements ?? Lossy<MachineJob>(from: decoder).elements
            }
        }
        do {
            let answer: Answer = try await send("GET", OpsPaths.jobs)
            return answer.jobs
        } catch MachineError.api(404, _, _, _) { return nil }
    }

    public func cancelJob(_ id: String) async throws { try await perform("DELETE", OpsPaths.job(id)) }

    static let jobTimeout: TimeInterval = 1800

    /// The route of the same name, its answer waited for.
    public func runJob(_ request: MachineJobRequest) async throws -> WireValue {
        guard let route = request.kind.route else { throw MachineError.unsendable }
        return try await send("POST", route, body: request.input, accept: [200, 201], wait: Self.jobTimeout)
    }
}
