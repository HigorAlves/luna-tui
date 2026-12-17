#if !APPSTORE
import Foundation
import LunaMachine
import Observation

/// The board is the Luna machine's: this wires it to the store (`MachineBacking`), the reports
/// that wait for the machine (`MachineReports`) and the sessions that take its tickets
/// (`RunMachine`). With no machine set up the store has a backing that reads nothing and every
/// screen says "Connect a Harness".
@MainActor
@Observable
final class MachineBoard {
    static let shared = MachineBoard(store: { .shared }, domain: { MachineConnection.shared.domains.tickets }, link: { MachineConnection.shared.client }, runs: { .shared })

    @ObservationIgnored private let store: () -> BoardStore
    @ObservationIgnored private let domain: () -> MachineTicketsDomain
    @ObservationIgnored private let reportsStore: () -> any OutboxStore
    @ObservationIgnored private let files: (local: any BoardFile, cache: any BoardFile)
    @ObservationIgnored private let link: () -> MachineClient
    @ObservationIgnored private let runs: () -> RunController?
    private(set) var backing: MachineBacking?
    private(set) var reports: MachineReports?
    @ObservationIgnored private let artifacts: TicketArtifacts
    @ObservationIgnored private var started = false
    @ObservationIgnored private var zoneWatch: (any NSObjectProtocol)?

    init(store: @escaping () -> BoardStore, domain: @escaping () -> MachineTicketsDomain, link: @escaping () -> MachineClient, runs: @escaping () -> RunController? = { nil },
         files: (local: any BoardFile, cache: any BoardFile) = (BoardDiskFile.live("board-local.json"), BoardDiskFile.live("board-cache.json")),
         reports: @escaping () -> any OutboxStore = { FileOutboxStore(url: BoardDiskFile.live("outbox.json").url) },
         artifacts: TicketArtifacts = .shared) {
        self.artifacts = artifacts
        self.store = store
        self.domain = domain
        self.link = link
        self.runs = runs
        self.files = files
        reportsStore = reports
    }

    /// At launch, before anything reads the board: as it was left, and followed from here on.
    func start(isTestHost: Bool = HookServer.isTestHost) {
        guard !started, !isTestHost else { return }
        started = true
        artifacts.clear()
        show()
    }

    /// The machine's board is the store's, once.
    func show() {
        guard backing == nil else { return }
        let store = store(), domain = domain()
        let reports = MachineReports(store: reportsStore(), client: { [link] in domain.refusal == nil ? link() : nil }, say: { [weak store] line in store?.refuse(line) })
        zoneWatch = NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak domain] _ in
            Task { @MainActor in await domain?.zoneMayHaveChanged() }
        }
        let machine = MachineBacking(source: domain, local: files.local, cache: files.cache, focused: { reports.focus($0, seconds: $1, day: $2) })
        machine.onLive = { reports.pump() }
        self.reports = reports
        backing = machine
        store.use(machine)
        runs()?.machine = RunMachine(claim: { task, run, kind in
            try await domain.act { try await $0.take(ticket: MachineBoardMap.wire(task), TicketTake(sessionId: MachineBoardMap.wire(run), agent: Self.agent(kind))) }
        }, told: { task, run, summary in
            reports.report(task, session: run.id, stage: .build, status: Self.status(run.state), summary: summary, costUsd: run.costUSD > 0 ? run.costUSD : nil)
        }, pull: { task, run, repo, number, branch in
            reports.report(task, session: run, pr: TicketSession.PR(repo: repo, number: number), branch: branch)
        }, check: { [weak store] task, run, step, done in
            Self.check(task, run: run, step: step, done: done, on: domain) { store?.refuse($0) }
        }, handOff: { task, run, branch, note in
            try await domain.act { try await $0.handOff(ticket: MachineBoardMap.wire(task), TicketHandoff(by: .session(MachineBoardMap.wire(run)), branch: branch, note: note)) }
        })
    }

    /// A step ticked as a session's (`X-Luna-By`), on the version held; refused, it is said.
    static func check(_ task: UUID, run: UUID, step: UUID, done: Bool, on source: any MachineTicketsSource, refused: @escaping @MainActor (String) -> Void) {
        let id = MachineBoardMap.wire(step)
        guard let seq = source.notes.subtasks[id].version else { return refused("That step isn't there any more.") }
        Task {
            do {
                if let kept = try await source.ask({ try await $0.editSubtask(ticket: MachineBoardMap.wire(task), id, ["done": .bool(done)], seq: seq, session: MachineBoardMap.wire(run)) }) { source.keep(kept) }
            } catch { if !(error is CancellationError) { refused(MachineBacking.words(error)) } }
        }
    }

    nonisolated static func agent(_ kind: AgentKind) -> TicketSession.Agent {
        switch kind {
        case .codex: .codex
        case .apple: .apple
        case .claudeCode, .opencode: .claudeCode
        }
    }

    nonisolated static func status(_ state: RunState?) -> TicketSession.Status {
        switch state {
        case .waitingOnYou, .blocked: .waiting
        case .done: .done
        case .failed, .stopped: .failed
        case .working, nil: .working
        }
    }
}
#endif
