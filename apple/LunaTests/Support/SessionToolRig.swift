import Foundation
import Testing
import LunaMachine
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A machine with one ticket a session may take, a session Luna runs, and the session tools on them.
@MainActor
final class SessionToolRig {
    final class Told { var lines: [(UUID, String)] = [] }
    let board: MachineBoardRig
    let fake = FakeTransport()
    let sessions: AgentSessionStore
    let runs: RunController
    let proposals: ProposalDesk
    let desk: SessionToolDesk
    let told = Told()
    var sources = SessionSources()
    var port = ProposalPort()
    var isOn = true
    var working = true
    var turn = 1
    var clock = Date(timeIntervalSince1970: 1_790_000_000)
    var checkout = SessionToolDesk.Checkout(branch: "fix", remote: "github.com/acme/app", head: "abc")
    var said: [String] = []
    var account: Result<String?, SessionSources.Away> = .success("higor")
    private(set) var session = UUID()
    private(set) var reports: [(UUID, UUID, String?)] = []
    private(set) var pulls: [String] = []

    static let takes: [String: WireValue] = ["actions": [TicketJSON.action("start"), TicketJSON.action("take_session"), TicketJSON.action("delete")]]

    init(tickets: [WireValue] = [TicketJSON.wire(SessionToolRig.takes)], hold: Duration = .seconds(30),
         sleep: (@MainActor (Duration) async -> Void)? = nil) {
        let board = MachineBoardRig(tickets: tickets), fake = fake
        self.board = board
        sessions = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake }, held: HookServer.HeldRequests())
        runs = RunController(store: { board.store }, sessions: sessions, catalog: HarnessCatalog(pluginsFile: URL(fileURLWithPath: "/nonexistent")), device: "here")
        // Set once `self` is whole: the closures read what a test sets later.
        let box = Box()
        proposals = ProposalDesk(holdFor: hold, isOn: { box.rig?.isOn ?? true }, port: { box.rig?.port ?? ProposalPort() },
                                 tell: { [told] in told.lines.append(($0, $1)) }, working: { _ in box.rig?.working ?? true }, current: { box.rig?.desk.current($0, session: $1) }, say: { box.rig?.said.append($0) }, turn: { _ in box.rig?.turn }, now: { box.rig?.clock ?? Date() },
                                 name: { _, number, id in number.map { "LUNA-\($0)" } ?? id },
                                 sleep: sleep)
        desk = SessionToolDesk(sources: { box.rig?.sources ?? SessionSources() }, runs: { [runs] in runs }, sessions: { [sessions] in sessions },
                               proposals: proposals, store: { board.store }, account: { _ in box.rig?.account ?? .success(nil) }, checkout: { _ in box.rig?.checkout ?? .init() }, now: { box.rig?.clock ?? Date() })
        box.rig = self
        sources.board = { board.store.board }
        sources.tickets = { board.domain }
        sources.detail = { id in try await board.domain.ask { try await $0.detail(ticket: id) }! }
        sources.diff = { id, file in try await board.domain.ask { try await $0.diff(ticket: id, file: file) }! }
        port.tickets = { rows in
            if let why = board.domain.refusal { throw SessionSources.Away(why) }
            return try await board.domain.ask { try await $0.create(ProposalContent.batch(rows)) }!
        }
        port.bind = { [runs] in try await runs.bind(UUID(uuidString: $0)!, to: $1) }
        port.pull = { [runs] in runs.reportPull(UUID(uuidString: $0)!, run: $1, repo: "github.com/\($2)", number: $3, branch: $4) }
        port.handOff = { [runs] in try await runs.handOff(UUID(uuidString: $0.ticket)!, from: $1, branch: $0.branch, note: $0.note, seq: $0.seq) }
        runs.machine = RunMachine(claim: { task, run, kind in
            try await board.domain.act { try await $0.take(ticket: MachineBoardMap.wire(task), TicketTake(sessionId: MachineBoardMap.wire(run), agent: MachineBoard.agent(kind))) }
        }, told: { [weak self] task, run, summary in self?.reports.append((task, run.id, summary)) },
        pull: { [weak self] _, _, repo, number, branch in self?.pulls.append("\(repo)#\(number) \(branch)") },
        check: { task, run, step, done in MachineBoard.check(task, run: run, step: step, done: done, on: board.domain) { _ in } },
        handOff: { task, run, branch, note in
            try await board.domain.act { try await $0.handOff(ticket: MachineBoardMap.wire(task), TicketHandoff(by: .session(MachineBoardMap.wire(run)), branch: branch, note: note)) }
        })
    }

    private final class Box { weak var rig: SessionToolRig? }

    func live() async throws {
        try await board.live()
        session = try await sessions.open(kind: .claudeCode, cwd: FileManager.default.temporaryDirectory, title: "Tighten")
    }

    var caller: SessionToolDesk.Caller { .init(session: session, who: "Claude Code in Tighten", folder: nil) }
    func call(_ name: String, _ json: String = "{}") async -> LunaMCPHost.ToolResult { await desk.call(name, json: json, caller: caller) }

    /// The machine says this session holds the ticket.
    func holds(seq: Int = 140) {
        board.says(["state": "in_session", "column": "Build", "execution": "session",
                    "session": ["sessionId": .string(MachineBoardMap.wire(session)), "agent": "claude-code", "client": "luna-notch", "status": "working"]], seq: seq)
    }
    func taken(status: Int = 201) {
        board.machine.answer("POST \(board.path)/session", status, TicketJSON.text(TicketJSON.wire([
            "state": "in_session", "column": "Build", "execution": "session", "seq": 150,
            "session": ["sessionId": .string(MachineBoardMap.wire(session)), "agent": "claude-code", "client": "luna-notch", "status": "working"]])))
    }
    /// Says something as the user, from a composer.
    func say(_ text: String, naming: Set<UUID> = []) async throws {
        let before = fake.steered.count
        try await sessions.send(text, to: session, naming: naming)
        // Into a turn under way, the agent says it took it.
        guard fake.steered.count > before, let id = fake.steered.last?.1 else { return }
        fake.feed.yield(.steer(id: id, delivered: true))
        await soon { self.sessions.sessions.first?.messages.first { $0.id == id }?.waiting == nil }
    }
}

/// Waits for `condition`, up to about three seconds; the test fails when it is still false then.
@MainActor
func soon(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async {
    for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    if !condition() { Issue.record("the condition was still false after about 3 s", sourceLocation: sourceLocation) }
}
