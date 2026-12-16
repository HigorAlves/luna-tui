import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// Start, with the board the machine's alone: what the machine allows is all that Start does.
@MainActor
struct MachineRunControllerTests {
    private let rig = MachineBoardRig()

    private func runs() -> RunController {
        RunController(store: { rig.store }, sessions: AgentSessionStore(makeTransport: { _, _, _, _, _ in FakeTransport() }, held: HookServer.HeldRequests()),
                      catalog: HarnessCatalog(pluginsFile: URL(fileURLWithPath: "/nonexistent")), device: "mac-1")
    }

    #if !APPSTORE
    @Test func startShowsOnlyWhereTheMachinesStartActionAllowsIt() async throws {
        try await rig.live()
        let controller = runs()
        #expect(controller.canStart(rig.task), "the ticket's start action is allowed")
        rig.says(["actions": [TicketJSON.action("start", "It is already running.")]], seq: 110)
        #expect(!controller.canStart(rig.task), "the machine's refusal is Start's")
        rig.says(["actions": [TicketJSON.action("start")]], seq: 120)
        rig.down()
        #expect(!controller.canStart(rig.task), "no machine, no Start")
    }

    /// Home's "Start next" is the first Intake ticket whose machine `start` action allows it, never one it refuses.
    @Test func startNextIsTheFirstIntakeTicketTheMachinesStartAllows() async throws {
        let refused = TicketJSON.wire(["number": 14, "order": 1, "actions": [TicketJSON.action("start", "A start is waiting on a gate.")]])
        let allowed = TicketJSON.wire(["id": .string("0f8c1d1e-0000-4000-8000-000000000015"), "number": 15, "order": 2, "seq": 101])
        let two = MachineBoardRig(tickets: [refused, allowed])
        try await two.live()
        let controller = RunController(store: { two.store }, sessions: AgentSessionStore(makeTransport: { _, _, _, _, _ in FakeTransport() }, held: HookServer.HeldRequests()),
                                       catalog: HarnessCatalog(pluginsFile: URL(fileURLWithPath: "/nonexistent")), device: "mac-1")
        let next = HomeNow.readyTicket(board: two.store.board) { controller.canStart($0) }
        #expect(next?.number == 15, "the first ticket's start is refused: the next one that is allowed")
        #expect(HomeNow.readyTicket(board: two.store.board) { _ in false } == nil)
    }

    @Test func startIsTheMachinesStartAndRunsNothingHere() async throws {
        try await rig.live()
        rig.machine.answer("POST \(rig.path)/start", 200, TicketJSON.text(TicketJSON.wire(["state": "triage", "column": "Triage", "seq": 130])))
        let controller = runs()
        controller.start(TicketJSON.id)
        await eventually("started") { rig.machine.count("POST \(rig.path)/start") == 1 }
        #expect(controller.liveSession(for: rig.task) == nil && rig.task.runs.isEmpty, "the machine's pipeline runs it: no session here")
    }
    #endif
}
