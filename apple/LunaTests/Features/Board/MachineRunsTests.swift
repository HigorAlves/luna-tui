import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Start on the machine's board: its pipeline, or a session of this Mac that says whose the ticket is.
@MainActor
struct MachineRunsTests {
    private let rig = MachineBoardRig(tickets: [TicketJSON.wire(["actions": [TicketJSON.action("start"), TicketJSON.action("take_session"), TicketJSON.action("delete")]])])

    private let fake = FakeTransport()

    private func controller() -> (RunController, AgentSessionStore) {
        let fake = fake, store = rig.store
        let sessions = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake }, held: HookServer.HeldRequests())
        return (RunController(store: { store }, sessions: sessions, catalog: HarnessCatalog(pluginsFile: URL(fileURLWithPath: "/nonexistent")), device: "here"), sessions)
    }

    private func withFolder() { rig.store.setFolder(FileManager.default.temporaryDirectory, for: UUID(uuidString: TicketJSON.project)!) }

    @Test func startIsThePipelinesAndOpensNoSession() async throws {
        try await rig.live()
        rig.machine.answer("POST \(rig.path)/start", 200, TicketJSON.text(TicketJSON.wire(["state": "triage", "column": "Triage", "running": true, "seq": 120])))
        let (runs, sessions) = controller()
        #expect(runs.canStart(rig.task))
        runs.start(TicketJSON.id)
        await eventually("started") { rig.task.columnId == "triage" }
        #expect(sessions.sessions.isEmpty && rig.task.runs.isEmpty && runs.running(in: rig.store.board) == [TicketJSON.id])
    }

    @Test func startOnThisMacNeedsItsFolderAndTheMachinesYes() async throws {
        try await rig.live()
        let (runs, _) = controller()
        #expect(runs.blockedHere(rig.task)?.contains("no folder on this Mac") == true)
        withFolder()
        #expect(runs.blockedHere(rig.task) == nil)
        rig.says(["actions": [TicketJSON.action("take_session", "Only a ticket that has not started can be worked by a session.")]], seq: 130)
        #expect(runs.blockedHere(rig.task) == "Only a ticket that has not started can be worked by a session.")
        rig.down()
        #expect(runs.blockedHere(rig.task)?.contains("isn't running") == true && !runs.canStart(rig.task))
    }

    /// The ticket is the session's before it is sent anything, under its own id; the run's token stays this Mac's.
    @Test func aSessionTakesTheTicketThenIsSentItsPrompt() async throws {
        try await rig.live()
        withFolder()
        let (runs, sessions) = controller()
        var claimed: [(UUID, AgentKind, Int)] = []
        runs.machine = RunMachine(claim: { [fake] task, run, kind in claimed.append((run, kind, fake.sent.count)) }, told: { _, _, _ in })
        let id = try await runs.launch(TicketJSON.id, on: .claudeCode)
        #expect(claimed.map(\.0) == [id] && claimed[0].1 == .claudeCode && claimed[0].2 == 0, "before the prompt")
        #expect(fake.sent.count == 1 && fake.sent[0].contains("Resume sessions") && fake.environment["LUNA_TASK"] == TicketJSON.id.uuidString && fake.environment["LUNA_TASK_TOKEN"]?.isEmpty == false)
        #expect(rig.task.runs.map(\.id) == [id] && sessions.sessions.count == 1)
        try await Task.sleep(for: .milliseconds(40))
        #expect(!rig.machine.requests.contains { $0.hasSuffix("/comments") }, "Luna's own status lines stay here")
    }

    /// For a hand-over it is stopped whole before anything else, and the machine isn't told a word of its own about it.
    @Test func itsSessionHereIsStoppedWholeForAHandOver() async throws {
        try await rig.live()
        withFolder()
        let (runs, sessions) = controller()
        var told = 0
        runs.machine = RunMachine(claim: { _, _, _ in }, told: { _, _, _ in told += 1 })
        #expect(runs.here(on: TicketJSON.id) == nil)
        let id = try await runs.launch(TicketJSON.id, on: .claudeCode)
        let before = told
        let here = try #require(runs.here(on: TicketJSON.id))
        #expect(here.session == id)
        await here.stop()
        #expect(rig.task.runs.last?.state == .stopped && rig.task.runs.last?.endedAt != nil && !runs.hasLiveRun(rig.task) && runs.here(on: TicketJSON.id) == nil && told == before)
        #expect(sessions.sessions.first { $0.id == id }?.status ?? .ended == .ended)
    }

    @Test func aTicketAnotherSessionHoldsStartsNothing() async throws {
        try await rig.live()
        withFolder()
        let (runs, sessions) = controller()
        runs.machine = RunMachine(claim: { _, _, _ in throw MachineError.api(status: 409, code: "session_held", message: "Another session holds it.") }, told: { _, _, _ in })
        await #expect(throws: MachineError.self) { try await runs.launch(TicketJSON.id, on: .claudeCode) }
        #expect(fake.sent.isEmpty && rig.task.runs.isEmpty && sessions.sessions.isEmpty)
    }

    @Test func whatASessionSaysIsToldOnlyWhileTheTicketIsIts() async throws {
        try await rig.live()
        let run = UUID()
        var told: [(RunState?, String?)] = []
        let (runs, _) = controller()
        runs.machine = RunMachine(claim: { _, _, _ in }, told: { _, r, summary in told.append((r.state, summary)) })
        rig.store.edit(TicketJSON.id) { $0.runs = [BoardRun(id: run, agentSessionId: nil, kind: .codex, startedAt: Date(), state: .working)] }
        runs.finish(TicketJSON.id, reason: "x")
        #expect(told.isEmpty, "the machine doesn't say it is this session's")
        rig.says(["state": "in_session", "column": "Build", "execution": "session", "session": ["sessionId": .string(run.uuidString.lowercased()), "agent": "codex", "status": "working"]], seq: 140)
        rig.store.edit(TicketJSON.id) { $0.runs[0].state = .working; $0.runs[0].endedAt = nil }
        runs.finish(TicketJSON.id, reason: "x")
        #expect(told.map(\.0) == [.done] && rig.task.machine?.session?.agent == "Codex" && rig.task.columnId == "build")
    }

    @Test func aRunsStateIsTheMachinesWord() {
        #expect(MachineBoard.status(.blocked) == .waiting && MachineBoard.status(.stopped) == .failed && MachineBoard.status(nil) == .working && MachineBoard.status(.done) == .done)
        #expect(MachineBoard.agent(.codex) == .codex && MachineBoard.agent(.apple) == .apple && MachineBoard.agent(.claudeCode) == .claudeCode)
    }
}
