import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The ticket pinned in its session: phases, criteria, clocks, budget, Looks right.
struct SessionTicketTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func setup(stage: String = BoardStage.build.rawValue) -> (Board, BoardTask, UUID) {
        var b = Board()
        let p = BoardProject(name: "Luna", prefix: "LUNA")
        b.projects = [p]
        let session = UUID()
        var t = BoardTask(number: 14, title: "Hook state hardening", columnId: stage, order: 1)
        t.projectId = p.id
        t.stageSince = now.addingTimeInterval(-3 * 3600)
        t.acceptance = [BoardCheck(text: "Survives a relaunch", done: true), BoardCheck(text: "No dropped approvals")]
        t.checklist = [BoardCheck(text: "Write the store", done: true)]
        var run = BoardRun(id: session, agentSessionId: "abc", kind: .claudeCode, startedAt: now.addingTimeInterval(-3600))
        run.phase = "Implementing"; run.phaseIndex = 1; run.totalPhases = 5
        run.spend = [BoardSpend(at: now, usd: 4.2)]
        t.runs = [run]
        b.tasks = [t]
        return (b, t, session)
    }

    @Test func itCarriesThePhaseTheCriteriaAndTheSubtasks() {
        let (b, t, s) = setup()
        let pin = SessionTicket.make(task: t, board: b, session: s, now: now)
        #expect(pin.phase == SessionTicket.Phase(name: "Implementing", number: 2, total: 5))
        #expect(pin.checks.map(\.kind) == [.criterion, .criterion, .subtask])
        #expect(pin.criteria == (1, 2))
        #expect(pin.card.kicker == "LUNA-14 · Ticket · Luna")
    }

    @Test func theMachinesStageAndGateClocksArePinnedNotCreatedToDone() {
        var (b, t, s) = setup()
        t.machine = BoardMachineFacts(ticketId: "t", state: "implementing", words: "building", clocks: [
            .init(kind: .stage, since: now.addingTimeInterval(-3 * 3600), limit: 4 * 3600, warn: false, overdue: false),
            .init(kind: .cycle, since: now.addingTimeInterval(-29 * 3600), limit: 72 * 3600, warn: false, overdue: false)])
        b.tasks = [t]
        let calm = SessionTicket.make(task: t, board: b, session: s, now: now)
        #expect(calm.clocks.contains { if case .stage(.build) = $0.kind { true } else { false } })
        #expect(!calm.clocks.contains { $0.kind == .waiting } && !calm.clocks.contains { $0.kind == .createdToDone })
        t.machine?.clocks.append(.init(kind: .gate, since: now.addingTimeInterval(-60), limit: 3600, warn: false, overdue: false))
        #expect(SessionTicket.make(task: t, board: b, session: s, now: now).clocks.contains { $0.kind == .waiting })
    }

    @Test func aRunWithoutAPhaseShowsNone() {
        var (b, t, s) = setup()
        t.runs[0].phase = nil
        b.tasks = [t]
        #expect(SessionTicket.make(task: t, board: b, session: s, now: now).phase == nil)
    }
}
