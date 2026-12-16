#if !APPSTORE
import Foundation
import LunaMachine
import Observation

// MARK: - MachineOpsDomain
// What the machine itself does, for the window's Machine mode (Labs: Machine
// mode). It reads only while the mode is shown: the view's own part and what
// the sidebar counts, then again when the stream says that part changed. Not
// shown, a change is only remembered. Each part fails by itself. The one poll
// is a running proof's, which nothing tells of, while Repos is shown.

@MainActor
@Observable
final class MachineOpsDomain: MachineDomainStore<MachineJob> {
    /// One thing read: its value, why the last read of it failed, whether one is out.
    struct Part<Value: Equatable & Sendable>: Equatable, Sendable {
        var value: Value?
        var problem: String?
        var isReading = false
        var readAt: Date?
    }

    enum PartName: CaseIterable, Sendable { case backlog, tickets, compliance, repos, floor, economy, jobs }

    /// The Floor's reads, each nil when its own failed.
    struct Floor: Equatable, Sendable {
        var week: OpsMetrics?
        var month: OpsMetrics?
        /// The week's of all of them, whichever repository is focused.
        var every: OpsMetrics?
        var repos: [OpsMetrics.ByRepo] = []
        var byEngine: [OpsMetrics.ByEngine]?
        var engines: [OpsEngine] = []
        var health: OpsHealth?
        /// Day by day over twice the range, so a tile can say how it changed; nil from a Harness without the route.
        var series: OpsSeries?
        /// The last runs, newest last; empty from a Harness without the route.
        var recent: [OpsRecentRuns.Run] = []
    }

    struct Job: Identifiable, Equatable, Sendable {
        let id: String
        let kind: MachineJob.Kind
        /// What it is about: a link, a target, a repository.
        let about: String
        var repo: OpsRepo?
        var state: MachineJob.State
        var problem: String?
        let startedAt: Date
        /// The route of the same name, held open: the machine has no `/jobs`.
        var isHeld = false
        var isOver: Bool { [.done, .failed, .cancelled].contains(state) }
    }

    struct Report: Identifiable, Equatable, Sendable {
        let id: String
        let report: DesignReport
        let link: String?
        let repo: OpsRepo?
        let at: Date
    }

    private(set) var backlog = Part<[BacklogItem]>()
    private(set) var tickets = Part<[OpsTicket]>()
    private(set) var drafts = Part<[ComplianceDraft]>()
    private(set) var repos = Part<[RepoHealth]>()
    private(set) var floor = Part<Floor>()
    private(set) var economy = Part<Economy>()
    /// The machine runs without the economy: its routes aren't there.
    private(set) var economyOff = false
    private(set) var economyRepo: OpsRepo?
    private(set) var floorRepo: MachineClient.MetricsRepo = .every
    /// The days every Floor chart and tile covers: 7 or 30.
    private(set) var range = 7
    /// What the economy saved a day, for the repository shown; nil when the Harness has no such route.
    private(set) var economySeries: OpsEconomySeries?
    /// Newest first.
    private(set) var jobs: [Job] = []
    private(set) var reports: [Report] = []
    /// A repository's proof, by its name on the wire.
    private(set) var proofs: [String: ConfigProof] = [:]
    /// What is being asked on an item, and why the last act on it was refused.
    private(set) var busy: Set<String> = []
    private(set) var refusals: [String: String] = [:]
    /// What the mode shows; nil while it isn't.
    private(set) var shown: MachineView?

    @ObservationIgnored private(set) var stale = Set(PartName.allCases)
    @ObservationIgnored private var reading: Set<PartName> = []
    /// Asked for by the person: read without waiting for more changes.
    @ObservationIgnored private var hurried: Set<PartName> = []
    @ObservationIgnored private var held: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var proving: Task<Void, Never>?
    @ObservationIgnored private let wait: @Sendable (Duration) async throws -> Void

    /// How long changes to the Floor gather before it is read, and between two looks at a proof.
    static let floorPause: Duration = .seconds(2)
    static let proofPause: Duration = .seconds(3)

    init(link: MachineLink, now: @escaping () -> Date = { Date() },
         wait: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.wait = wait
        super.init(link: link, now: now)
    }

    // MARK: What is shown

    /// The mode shows a view, or (nil) isn't up.
    func show(_ view: MachineView?) {
        shown = view
        openEconomy()
        refreshShown()
        followProofs()
    }

    func focusFloor(_ repo: MachineClient.MetricsRepo) {
        guard repo != floorRepo else { return }
        floorRepo = repo
        hurried.insert(.floor)
        refresh(.floor)
    }
    func focusFloor(_ repo: OpsRepo) { focusFloor(.one(repo)) }

    /// One range for the whole Floor and the economy's charts.
    func setRange(_ days: Int) {
        guard [7, 30].contains(days), days != range else { return }
        range = days
        hurried.insert(.floor)
        hurried.insert(.economy)
        refresh(.floor)
        refresh(.economy)
    }

    func showEconomy(_ repo: OpsRepo?) {
        guard repo != economyRepo else { return }
        economyRepo = repo
        economy = Part()
        economySeries = nil
        refresh(.economy)
    }

    /// The Economy is one repository's: it opens on the first.
    private func openEconomy() {
        if shown == .economy, economyRepo == nil { showEconomy(repos.value?.map(\.repo).min()) }
    }

    private var wanted: Set<PartName> {
        guard let shown else { return [] }
        // The sidebar's counts and repositories, whatever view is up.
        let always: Set<PartName> = [.backlog, .tickets, .compliance, .repos]
        return switch shown {
        // Running shows the pool, which the Floor reads.
        case .floor, .running: always.union([.floor])
        case .economy: always.union([.economy])
        case .design: always.union([.jobs])
        case .backlog, .tickets, .compliance, .repos: always
        }
    }

    /// The sidebar's number for a view; nil when there is none to say.
    func count(_ view: MachineView) -> Int? {
        switch view {
        case .backlog: backlog.value?.count
        case .tickets: tickets.value?.filter { !$0.waiting.isEmpty }.count
        case .compliance: drafts.value?.filter(\.isWaiting).count
        case .floor: repos.value?.filter { $0.pending != nil }.count
        case .running, .repos: nil
        case .economy: nil
        case .design: jobs.filter { !$0.isOver }.count
        }
    }

    /// Whether that number waits on you.
    func waits(_ view: MachineView) -> Bool {
        [.tickets, .compliance, .floor].contains(view) && (count(view) ?? 0) > 0
    }

    /// Why the machine isn't heard, in its words: said until it is live again, each try included.
    private(set) var away: String?

    override func statusChanged(_ now: MachineConnection.Status) {
        super.statusChanged(now)
        switch now {
        case .down(let why): if away != why { away = why }
        case .live, .off: if away != nil { away = nil }
        case .connecting: break
        }
    }

    /// Why nothing can be sent now, as a key's reason; nil when it can.
    var offline: String? { status == .live ? nil : status == .connecting && away == nil ? "still connecting to the Harness" : "the Harness can't be reached" }

    // MARK: Reading

    override func read(_ listed: MachineClient.TaskList?) async throws {
        // Anything may have changed while the stream was away. A part that fails says so itself.
        stale = Set(PartName.allCases)
        refreshShown()
    }

    override func heard(_ message: StreamMessage) {
        super.heard(message)
        switch message {
        case .changed(let change):
            switch change.area {
            case .backlog: changed(.backlog)
            case .tickets: changed(.tickets)
            case .compliance: changed(.compliance)
            case .economy: changed(.economy)
            case .repos: changed(.repos)
            case .floor: changed(.floor)
            case .job: if let id = change.id { jobChanged(id) }
            default: break
            }
        case .runStarted, .runEnded: changed(.floor)
        default: break
        }
    }

    private func changed(_ part: PartName) {
        stale.insert(part)
        refresh(part)
    }

    private func refreshShown() {
        for part in wanted where stale.contains(part) { refresh(part) }
    }

    /// Reads a part now if it shows, else when it does. One read of it at a time: what changes meanwhile is read after.
    func refresh(_ part: PartName) {
        stale.insert(part)
        guard status == .live || status == .connecting, wanted.contains(part), !reading.contains(part) else { return }
        reading.insert(part)
        Task { [weak self] in
            while let self, stale.contains(part), wanted.contains(part), status != .off {
                if part == .floor, floor.value != nil, !hurried.contains(part) { await gather(part) }
                hurried.remove(part)
                stale.remove(part)
                await load(part)
                if status != .live, status != .connecting { break }
            }
            self?.reading.remove(part)
        }
    }

    /// What changes for a moment is read once, unless the person asks meanwhile.
    private func gather(_ part: PartName) async {
        for _ in 0..<10 where !hurried.contains(part) { try? await wait(Self.floorPause / 10) }
    }

    /// The parts a view is made of, now.
    func refresh(view: MachineView) {
        hurried.insert(.floor)
        switch view {
        case .floor: refresh(.floor); refresh(.repos)
        case .running: refresh(.floor)
        case .backlog: refresh(.backlog)
        case .tickets: refresh(.tickets)
        case .compliance: refresh(.compliance)
        case .economy: refresh(.economy)
        case .repos: refresh(.repos)
        case .design: refresh(.jobs)
        }
    }

    private func load(_ part: PartName) async {
        switch part {
        case .backlog: await load(\.backlog) { try await $0.backlog() }
        case .tickets: await load(\.tickets) { try await $0.opsTickets() }
        case .compliance: await load(\.drafts) { try await $0.complianceDrafts() }
        case .repos:
            await load(\.repos) { try await $0.opsRepos() }
            openEconomy()
        case .floor: await loadFloor()
        case .economy: await loadEconomy()
        case .jobs: await loadJobs()
        }
    }

    private func load<Value>(_ path: ReferenceWritableKeyPath<MachineOpsDomain, Part<Value>>, _ read: (MachineClient) async throws -> Value) async {
        self[keyPath: path].isReading = true
        do {
            if let value = try await ask(read) {
                self[keyPath: path] = Part(value: value, problem: nil, isReading: false, readAt: now())
                return
            }
        } catch {
            if !Self.isCancelled(error) { self[keyPath: path].problem = Self.words(error) }
        }
        self[keyPath: path].isReading = false
    }

    private func loadFloor() async {
        floor.isReading = true
        let repo = floorRepo
        var problem: String?
        func tried<T: Sendable>(_ read: @Sendable (MachineClient) async throws -> T) async -> T? {
            do { return try await ask(read) } catch {
                if !Self.isCancelled(error), problem == nil { problem = Self.words(error) }
                return nil
            }
        }
        let week = await tried { try await $0.metrics(since: "7d", repo: repo, groupBy: repo == .every ? "repo" : nil) }
        let month = await tried { try await $0.metrics(since: "30d", repo: repo) }
        let every = repo == .every ? week : await tried { try await $0.metrics(since: "7d", groupBy: "repo") }
        // A machine from before engines refuses the grouping: no table, no error.
        let engines = try? await ask { try await $0.metrics(since: "7d", repo: repo, groupBy: "engine").byEngine }
        let health = await tried { try await $0.opsHealth() }
        let catalog = await tried { try await $0.opsEngines() }
        // History is optional: a Harness from before it answers 404, and the Floor keeps its totals.
        let days = range
        let series = try? await ask { try await $0.metricsSeries(since: "\(days * 2)d", repo: repo) }
        let recent = try? await ask { try await $0.recentRuns(limit: 30, repo: repo).runs }
        guard status != .off, repo == floorRepo else { floor.isReading = false; return }
        guard week != nil || month != nil || health != nil else {
            floor.problem = problem
            floor.isReading = false
            return
        }
        let before = floor.value
        floor = Part(value: Floor(week: week, month: month, every: every ?? before?.every, repos: every?.byRepo ?? before?.repos ?? [], byEngine: engines ?? nil,
                                  engines: catalog ?? before?.engines ?? [], health: health ?? before?.health,
                                  series: series ?? before?.series, recent: recent ?? before?.recent ?? []),
                     problem: problem, isReading: false, readAt: now())
    }

    private func loadEconomy() async {
        guard let repo = economyRepo else { return }
        economy.isReading = true
        do {
            if let answer = try await ask({ (client: MachineClient) in (try await client.economy(repo)) }), repo == economyRepo {
                economyOff = answer == nil
                economy = Part(value: answer, problem: nil, isReading: false, readAt: now())
                let days = range
                if answer != nil, let series = try? await ask({ try await $0.economySeries(repo: repo, since: "\(days)d") }), repo == economyRepo { economySeries = series }
                return
            }
        } catch {
            if !Self.isCancelled(error), repo == economyRepo { economy.problem = Self.words(error) }
        }
        economy.isReading = false
    }

    // MARK: Writing

    /// Sends one act on an item and reads its list again. Nil when it was done, else why not, in the machine's
    /// words. One at a time on an item; nothing is queued.
    @discardableResult
    func act(on id: String, _ part: PartName, _ work: (MachineClient) async throws -> Void) async -> String? {
        guard offline == nil else { return "The Harness can't be reached; nothing was sent" }
        guard !busy.contains(id) else { return "The Harness is still answering" }
        busy.insert(id)
        refusals[id] = nil
        defer { busy.remove(id) }
        var problem: String?
        do { _ = try await ask { try await work($0) } } catch {
            problem = Self.isCancelled(error) ? nil : Self.words(error)
            refusals[id] = problem
        }
        // A refusal is often the list being old: it is read again too.
        stale.insert(part)
        if wanted.contains(part) {
            await read(part)
        }
        return problem
    }

    /// Read before the act is over, so what it changed shows as it ends.
    private func read(_ part: PartName) async {
        guard !reading.contains(part) else { return }
        reading.insert(part)
        stale.remove(part)
        await load(part)
        reading.remove(part)
        if stale.contains(part) { refresh(part) }
    }

    /// A refusal read and put away.
    func forgetRefusal(_ id: String) { refusals[id] = nil }

    func setPool(_ work: @escaping (MachineClient) async throws -> OpsPool) async -> String? {
        await act(on: "pool", .floor) { _ = try await work($0) }
    }

    /// A draft answered by the machine takes its place at once.
    func actDraft(_ id: String, _ work: (MachineClient) async throws -> ComplianceDraft) async -> String? {
        await act(on: id, .compliance) { _ = try await work($0) }
    }

    // MARK: Jobs

    /// Starts minutes of work: a job, or the route itself on a machine without jobs. Why it wasn't; nil when it was.
    func start(_ kind: MachineJob.Kind, input: [String: WireValue], repo: OpsRepo?, about: String) async -> String? {
        guard offline == nil else { return "The Harness can't be reached; nothing was sent" }
        var input = input
        if let repo { input["repo"] = .string(repo.raw) }
        let request = MachineJobRequest(kind: kind, input: input), key = UUID().uuidString
        do {
            guard let answer = try await ask({ (client: MachineClient) in try await client.startJob(request, key: key) }) else {
                return "The Harness was lost while it answered. Look here again before asking twice."
            }
            if let job = answer {
                jobs.insert(Job(id: job.id, kind: kind, about: about, repo: repo, state: job.state, problem: job.error, startedAt: now()), at: 0)
                if job.isOver { finished(job) }
            } else {
                hold(request, id: "held-" + key, repo: repo, about: about)
            }
            return nil
        } catch {
            return Self.isCancelled(error) ? nil : Self.words(error)
        }
    }

    private func hold(_ request: MachineJobRequest, id: String, repo: OpsRepo?, about: String) {
        jobs.insert(Job(id: id, kind: request.kind, about: about, repo: repo, state: .running, startedAt: now(), isHeld: true), at: 0)
        // Not `ask`: it outlives a stream that drops, and forgetting (or Stop) cancels it.
        let client = link.client
        held[id] = Task { [weak self] in
            do {
                let result = try await client.runJob(request)
                if !Task.isCancelled { self?.end(id, .done, nil, result) }
            } catch {
                if !Self.isCancelled(error) { self?.end(id, .failed, Self.words(error), nil) }
            }
            if !Task.isCancelled { self?.held[id] = nil }
        }
    }

    /// Asks it to stop.
    func cancel(_ job: Job) async {
        if let task = held.removeValue(forKey: job.id) {
            task.cancel()
            end(job.id, .cancelled, nil, nil)
        } else if !job.isHeld {
            await act(on: job.id, .jobs) { try await $0.cancelJob(job.id) }
        }
    }

    private func jobChanged(_ id: String) {
        guard jobs.contains(where: { $0.id == id }) else { return changed(.jobs) }
        Task { [weak self] in
            guard let job = try? await self?.ask({ try await $0.job(id) }) else { return }
            self?.finished(job)
        }
    }

    private func loadJobs() async {
        guard let listed = try? await ask({ (client: MachineClient) in try await client.jobs() }), let listed else { return }
        for job in listed.reversed() where job.kind != .unknown {
            if !jobs.contains(where: { $0.id == job.id }) {
                jobs.insert(Job(id: job.id, kind: job.kind, about: "", repo: nil, state: job.state, problem: job.error,
                                startedAt: job.startedAt.flatMap(MachineTime.date) ?? now()), at: 0)
            }
            finished(job)
        }
    }

    private func finished(_ job: MachineJob) {
        end(job.id, job.state, job.error, job.state == .done ? job.result : nil)
    }

    private func end(_ id: String, _ state: MachineJob.State, _ problem: String?, _ result: WireValue?) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        let wasOver = jobs[i].isOver
        jobs[i].state = state
        jobs[i].problem = problem.map { OpsText.line($0) }
        guard state == .done, !wasOver || !reports.contains(where: { $0.id == id }) else { return }
        let job = jobs[i]
        switch job.kind {
        case .designSpec, .designAudit:
            guard !reports.contains(where: { $0.id == id }) else { return }
            guard let report = try? result?.decoded(as: DesignReport.self) else {
                jobs[i].state = .failed
                jobs[i].problem = "The Harness answered a report Luna can't read."
                return
            }
            reports.insert(Report(id: id, report: report, link: job.kind == .designSpec ? job.about : nil, repo: job.repo, at: now()), at: 0)
        case .economyImport: if !wasOver { changed(.economy) }
        case .releaseNotes, .changeEvidence, .statusReport, .accessReview: if !wasOver { changed(.compliance) }
        case .dockerCleanup, .unknown: break
        }
    }

    /// The report's ticket, on the machine's board: its id, or why not.
    func makeTicket(of report: Report) async -> Result<String, MachineOpsProblem> {
        guard offline == nil else { return .failure(.init("The Harness can't be reached; nothing was sent")) }
        do {
            let id = try await ask { try await $0.makeTicket(of: report.report, link: report.link, repo: report.repo) }
            return id.map { .success($0) } ?? .failure(.init("Luna stopped asking."))
        } catch { return .failure(.init(Self.words(error))) }
    }

    func dismiss(_ job: Job) { jobs.removeAll { $0.id == job.id && $0.isOver } }
    func dismiss(_ report: Report) { reports.removeAll { $0.id == report.id } }

    // MARK: Proofs

    func prove(_ repo: OpsRepo) async -> String? {
        await act(on: "prove:" + repo.raw, .repos) { client in
            let proof = try await client.proveConfig(repo)
            proofs[repo.raw] = proof
            followProofs()
        }
    }

    private func followProofs() {
        let runs = proofs.values.contains(where: \.isRunning)
        guard shown == .repos, runs else {
            proving?.cancel()
            proving = nil
            return
        }
        guard proving == nil else { return }
        proving = Task { [weak self] in
            while let self, !Task.isCancelled {
                try? await wait(Self.proofPause)
                for (repo, proof) in proofs where proof.isRunning && !Task.isCancelled {
                    do { if let next = try await ask({ try await $0.configProof(proof.id) }) { proofs[repo] = next } }
                    catch MachineError.api(404, _, _, _) { proofs[repo] = nil }
                    catch {}
                }
                if Task.isCancelled { return }
                if !proofs.values.contains(where: \.isRunning) { proving = nil; return }
            }
        }
    }

    // MARK: Forgetting

    override func forget() {
        super.forget()
        for task in held.values { task.cancel() }
        held = [:]
        proving?.cancel()
        proving = nil
        stale = Set(PartName.allCases)
        hurried = []
        // Called at each change of the settings while it is off: nothing to say when nothing is held.
        if backlog != Part() { backlog = Part() }
        if tickets != Part() { tickets = Part() }
        if drafts != Part() { drafts = Part() }
        if repos != Part() { repos = Part() }
        if floor != Part() { floor = Part() }
        if economy != Part() { economy = Part() }
        if economyOff { economyOff = false }
        if economyRepo != nil { economyRepo = nil }
        if floorRepo != .every { floorRepo = .every }
        if range != 7 { range = 7 }
        if economySeries != nil { economySeries = nil }
        if !jobs.isEmpty { jobs = [] }
        if !reports.isEmpty { reports = [] }
        if !proofs.isEmpty { proofs = [:] }
        if !busy.isEmpty { busy = [] }
        if !refusals.isEmpty { refusals = [:] }
    }

    private static func isCancelled(_ error: Error) -> Bool { error is CancellationError || Task.isCancelled }

    static func words(_ error: Error) -> String {
        OpsText.line((error as? MachineError)?.message ?? error.localizedDescription, max: 400)
    }
}

struct MachineOpsProblem: Error, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
}

/// The machine's times, with or without their fractions.
enum MachineTime {
    static func date(_ text: String) -> Date? {
        (try? Date(text, strategy: .iso8601.year().month().day().timeZone(separator: .omitted).time(includingFractionalSeconds: true)))
            ?? (try? Date(text, strategy: .iso8601))
    }
    /// "2 d"; nil for a time that can't be read.
    static func age(_ text: String, now: Date) -> String? { date(text).map { GitInbox.age($0, now: now) } }
}
#endif
