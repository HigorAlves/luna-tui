import Foundation
import Observation

// What the machine's Docker holds, and its cleanup (the machine's `/docker/usage`, `/docker/cleanup` and
// `settings/docker`). A cleanup is a `docker_cleanup` job: a dry run lists what would go and removes nothing.

extension MachineClient {
    public enum DockerPaths {
        public static let usage = MachinePath("docker", "usage")
        /// `POST` with `{ dryRun }` and an Idempotency-Key: a job, answered 202.
        public static let cleanup = MachinePath("docker", "cleanup")
    }

    /// 404 on a machine older than the cleanup.
    public func dockerUsage() async throws -> DockerUsage { try await send("GET", DockerPaths.usage) }

    /// The key names this one start, so a retry isn't a second.
    public func startDockerCleanup(dryRun: Bool, key: String) async throws -> MachineJob {
        try await send("POST", DockerPaths.cleanup, body: ["dryRun": dryRun], .key(key), accept: [200, 202], wait: Self.writeTimeout)
    }
}

/// `GET /docker/usage`: each kind's size as `docker system df` says it, the total, the last cleanup that ended.
public struct DockerUsage: Decodable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case images, buildCache, volumes, containers

        public var title: String {
            switch self {
            case .images: "Images"
            case .buildCache: "Build cache"
            case .volumes: "Volumes"
            case .containers: "Containers"
            }
        }
    }

    public struct KindUsage: Equatable, Sendable, Identifiable {
        public let kind: Kind
        public let totalBytes: Double
        /// What no container uses.
        public let reclaimableBytes: Double
        /// The part the machine made; nil when Docker can't tell (the build cache).
        public let machineBytes: Double?
        public var id: Kind { kind }
    }

    /// In the order the pane shows them; a kind the machine leaves out is not here.
    public let kinds: [KindUsage]
    public let totalBytes: Double
    /// The newest cleanup that ended and was no dry run.
    public let lastRun: DockerCleanupRun?
    /// A cleanup is queued or running.
    public let running: Bool

    public func kind(_ kind: Kind) -> KindUsage? { kinds.first { $0.kind == kind } }

    private struct Sizes: Decodable {
        let totalBytes: Double
        let reclaimableBytes: Double
        let machineBytes: Double?
        enum CodingKeys: String, CodingKey { case totalBytes, reclaimableBytes, machineBytes }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            totalBytes = c.lenient(.totalBytes) ?? 0
            reclaimableBytes = c.lenient(.reclaimableBytes) ?? 0
            machineBytes = c.lenient(.machineBytes)
        }
    }

    enum CodingKeys: String, CodingKey { case kinds, totalBytes, lastRun, running }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let sizes: [String: Sizes] = c.lenient(.kinds) ?? [:]
        kinds = Kind.allCases.compactMap { kind in
            sizes[kind.rawValue].map { KindUsage(kind: kind, totalBytes: $0.totalBytes, reclaimableBytes: $0.reclaimableBytes, machineBytes: $0.machineBytes) }
        }
        totalBytes = c.lenient(.totalBytes) ?? 0
        lastRun = c.lenient(.lastRun)
        running = c.lenient(.running) ?? false
    }

    /// Bytes in the system's own units ("52 GB").
    public static func size(_ bytes: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(max(0, bytes).rounded()), countStyle: .file)
    }
}

/// A cleanup job, as `/docker/usage` names its last one.
public struct DockerCleanupRun: Decodable, Equatable, Sendable {
    public let jobId: String
    public let state: MachineJob.State
    public let createdAt: String?
    public let finishedAt: String?
    /// Nil until it ends, and when it failed.
    public let result: DockerCleanupResult?
    /// Why it failed, in the machine's words.
    public let error: String?

    private struct Problem: Decodable { let message: String }

    enum CodingKeys: String, CodingKey { case jobId, state, createdAt, finishedAt, result, error }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jobId = try c.decode(String.self, forKey: .jobId)
        state = c.lenient(.state) ?? .unknown
        createdAt = c.lenient(.createdAt)
        finishedAt = c.lenient(.finishedAt)
        result = c.lenient(.result)
        error = c.lenient(Problem.self, .error)?.message ?? c.lenient(String.self, .error)
    }
}

/// What a `docker_cleanup` job answers: what it removed, or on a dry run what a real run would remove.
public struct DockerCleanupResult: Decodable, Equatable, Sendable {
    public enum Trigger: String, LenientEnum { case person, schedule, disk, unknown }

    public struct Item: Decodable, Equatable, Sendable, Identifiable {
        public enum Kind: String, LenientEnum {
            case image, container, volume, network, buildCache = "build_cache", unknown

            public var title: String {
                switch self {
                case .image: "Image"
                case .container: "Container"
                case .volume: "Volume"
                case .network: "Network"
                case .buildCache: "Build cache"
                case .unknown: "Other"
                }
            }
        }

        public let kind: Kind
        public let name: String
        public let bytes: Double
        public var id: String { "\(kind.rawValue)/\(name)" }

        enum CodingKeys: String, CodingKey { case kind, name, bytes }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            kind = c.lenient(.kind) ?? .unknown
            name = c.lenient(.name) ?? ""
            bytes = c.lenient(.bytes) ?? 0
        }
    }

    public let dryRun: Bool
    public let trigger: Trigger
    public let items: [Item]
    /// The items' bytes; on a dry run, what a real run would free.
    public let freedBytes: Double
    /// What Docker refused to remove.
    public let failed: [Item]

    enum CodingKeys: String, CodingKey { case dryRun, trigger, items, freedBytes, failed }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dryRun = c.lenient(.dryRun) ?? false
        trigger = c.lenient(.trigger) ?? .unknown
        items = c.list(.items)
        freedBytes = c.lenient(.freedBytes) ?? 0
        failed = c.list(.failed)
    }

    /// A job's `result`; nil when it holds none, or no cleanup.
    public init?(_ wire: WireValue?) {
        guard let wire, case .object = wire, let read = try? wire.decoded(as: DockerCleanupResult.self) else { return nil }
        self = read
    }
}

/// `settings/docker`'s values as Luna edits them, with the machine's defaults. Keys Luna doesn't know stay. Pure.
public struct DockerValues: Equatable, Sendable {
    public enum Schedule: String, CaseIterable, Sendable {
        case off, daily, weekly, unknown

        public var title: String {
            switch self {
            case .off: "Off"
            case .daily: "Daily"
            case .weekly: "Weekly"
            case .unknown: "Other"
            }
        }
    }

    public var values: [String: WireValue]
    public init(values: [String: WireValue]) { self.values = values }

    public var schedule: Schedule {
        get { values["schedule"]?.string.map { Schedule(rawValue: $0) ?? .unknown } ?? .daily }
        set { values["schedule"] = .string(newValue.rawValue) }
    }
    /// Above this much Docker data, a cleanup runs before its time.
    public var diskLimitGb: Int {
        get { values["diskLimitGb"]?.int ?? 80 }
        set { values["diskLimitGb"] = .int(newValue) }
    }
    /// The build cache a cleanup keeps, so the next image build stays fast.
    public var keepBuildCacheGb: Int {
        get { values["keepBuildCacheGb"]?.int ?? 20 }
        set { values["keepBuildCacheGb"] = .int(newValue) }
    }
    /// Also remove unused data the machine did not make.
    public var includeOther: Bool {
        get { values["includeOther"]?.bool ?? false }
        set { values["includeOther"] = .bool(newValue) }
    }
}

// MARK: - DockerDesk
// What Settings → Harness → Storage reads and starts: the usage, and a cleanup that is always a dry run first.
// The real run goes only from Confirm on that dry run's list. A job is read again until it ends.

@MainActor
@Observable
public final class DockerDesk {
    public enum Phase: Equatable, Sendable {
        case idle
        /// The dry run is running.
        case previewing
        /// What a real run would remove: Confirm sends it.
        case preview(DockerCleanupResult)
        /// The real run is running.
        case cleaning
        case done(DockerCleanupResult)
        case failed(String)
    }

    public private(set) var usage: DockerUsage?
    public private(set) var isLoading = false
    /// Why the usage couldn't be read, in the machine's words.
    public private(set) var problem: String?
    /// The Harness answered 404: it has no cleanup yet.
    public private(set) var isOlderMachine = false
    public private(set) var phase: Phase = .idle

    @ObservationIgnored private let client: @MainActor () -> MachineClient
    @ObservationIgnored private let pause: @Sendable (Duration) async -> Void
    @ObservationIgnored private var forgotten = 0

    public init(client: @escaping @MainActor () -> MachineClient, pause: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.client = client
        self.pause = pause
    }

    public var isBusy: Bool { phase == .previewing || phase == .cleaning }
    /// A dry run listed something to remove.
    public var canConfirm: Bool { if case .preview(let r) = phase { !r.items.isEmpty } else { false } }

    public func load() async {
        let asked = forgotten
        isLoading = true
        defer { if asked == forgotten { isLoading = false } }
        do {
            let read = try await client().dockerUsage()
            guard asked == forgotten else { return }
            usage = read
            problem = nil
            isOlderMachine = false
        } catch {
            guard asked == forgotten else { return }
            if Self.isMissing(error) {
                isOlderMachine = true
                problem = Self.olderMachine
            } else {
                problem = Self.words(error)
            }
        }
    }

    /// A dry run: what a real cleanup would remove. Nothing is removed.
    public func preview() async {
        guard !isBusy else { return }
        phase = .previewing
        phase = await run(dryRun: true)
    }

    /// The real cleanup, only after a dry run listed something.
    public func confirm() async {
        guard canConfirm else { return }
        phase = .cleaning
        let ended = await run(dryRun: false)
        phase = ended
        if case .done = ended { await load() }
    }

    public func dismiss() { if !isBusy { phase = .idle } }

    public func forget() {
        forgotten += 1
        usage = nil
        problem = nil
        isOlderMachine = false
        isLoading = false
        phase = .idle
    }

    private func run(dryRun: Bool) async -> Phase {
        let asked = forgotten
        do {
            var job = try await client().startDockerCleanup(dryRun: dryRun, key: "docker-cleanup-\(UUID().uuidString)")
            while !job.isOver {
                await pause(.seconds(2))
                guard asked == forgotten else { return .idle }
                job = try await client().job(job.id)
            }
            guard asked == forgotten else { return .idle }
            guard job.state == .done else { return .failed(job.error ?? "The cleanup \(job.state.rawValue).") }
            guard let result = DockerCleanupResult(job.result) else { return .failed("The Harness answered no list.") }
            return dryRun ? .preview(result) : .done(result)
        } catch {
            guard asked == forgotten else { return .idle }
            if Self.isMissing(error) {
                isOlderMachine = true
                return .failed(Self.olderMachine)
            }
            return .failed(Self.words(error))
        }
    }

    nonisolated public static let olderMachine = "This Harness has no Docker cleanup yet. Update the Harness to use this."

    nonisolated static func isMissing(_ error: any Error) -> Bool {
        if case .api(404, _, _, _)? = error as? MachineError { return true }
        return false
    }

    nonisolated static func words(_ error: any Error) -> String { (error as? MachineError)?.message ?? error.localizedDescription }
}
