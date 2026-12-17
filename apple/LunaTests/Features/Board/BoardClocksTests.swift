import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The ticket's clocks as the machine counts them (its SLA settings): computed when shown, amber from 80 %, red past it;
/// and a project's month budget holding a Start on this Mac.
struct BoardClocksTests {
    private let now = Date(timeIntervalSince1970: 1_793_000_000)

    private func task(_ column: String = BoardStage.build.rawValue, minutesInStage: Double = 0, clocks: [BoardMachineFacts.Clock] = []) -> BoardTask {
        var t = BoardTask(number: 1, title: "Hook state hardening", columnId: column, order: 1)
        t.createdAt = now.addingTimeInterval(-29 * 3600)
        t.stageSince = now.addingTimeInterval(-minutesInStage * 60)
        var facts = BoardMachineFacts(ticketId: "t", state: "implementing", words: "building")
        facts.clocks = clocks
        t.machine = facts
        return t
    }

    private func clock(_ kind: BoardMachineFacts.Clock.Kind, minutes: Double, of limit: Double) -> BoardMachineFacts.Clock {
        .init(kind: kind, since: now.addingTimeInterval(-minutes * 60), limit: limit * 60, warn: false, overdue: minutes >= limit)
    }

    @Test func theMachinesClocksAreTheTicketsAndTheirTones() {
        let t = task(clocks: [clock(.gate, minutes: 52, of: 60), clock(.stage, minutes: 200, of: 240), clock(.cycle, minutes: 29 * 60, of: 72 * 60)])
        let clocks = BoardClocks.clocks(t, now: now)
        #expect(clocks.map(\.label) == ["Waiting on you", "Build", "Created → done"])
        #expect(BoardClocks.text(clocks[0]) == "52m of 1h" && clocks[0].tone == .warn, "amber from 80 %")
        #expect(BoardClocks.text(clocks[1], prefix: true) == "Build 3h 20m of 4h" && clocks[1].tone == .warn)
        #expect(BoardClocks.text(clocks[2]) == "1d 5h of 3d" && clocks[2].tone == .plain)
        let over = BoardClocks.clocks(task(clocks: [clock(.gate, minutes: 130, of: 60)]), now: now)[0]
        #expect(over.tone == .over && BoardClocks.text(over) == "over by 1h 10m", "red past it")
        #expect(BoardClocks.clocks(task(), now: now).isEmpty, "each clock is missing while its condition doesn't hold")
    }

    @Test func theCardShowsTheGateWhileItWaitsElseAStageRunningLong() {
        #expect(BoardClocks.cardClock(task(clocks: [clock(.stage, minutes: 30, of: 240)]), now: now) == nil, "a stage well inside its limit says nothing")
        #expect(BoardClocks.cardClock(task(clocks: [clock(.gate, minutes: 5, of: 60), clock(.stage, minutes: 30, of: 240)]), now: now)?.kind == .waiting)
        #expect(BoardClocks.cardClock(task(clocks: [clock(.stage, minutes: 220, of: 240)]), now: now)?.kind == .stage(.build))
    }

    @Test func theOneTimerWakesWhenAClockTurns() {
        var b = Board()
        b.tasks = [task(clocks: [clock(.stage, minutes: 60, of: 240)])]
        let next = BoardClocks.nextTurn(board: b, now: now)
        #expect(next == now.addingTimeInterval((240 * 0.8 - 60) * 60), "Build turns amber at 80 % of 4h")
        let boundaries = PlanClock.boundaries(board: b, today: BoardLogic.dayKey(now), now: now)
        #expect(boundaries.contains { $0.kind == .clock }, "PlanClock's one timer is set to it")
        #expect(PlanClock.nudge(for: PlanClock.Boundary(at: now, kind: .clock), board: b, now: now) == nil, "a clock turning says nothing")
    }

    @Test func aStageSinceIsRecordedElseTheLastMoveElseTheMakingOfIt() {
        var old = task(); old.stageSince = nil
        old.activity = [BoardActivity(at: now.addingTimeInterval(-600), who: "You", what: "moved Plan → Build")]
        #expect(BoardClocks.stageSince(old) == now.addingTimeInterval(-600), "before clocks: its last move")
        old.activity = []
        #expect(BoardClocks.stageSince(old) == old.createdAt)
    }

    @Test func aProjectsMonthBudgetHoldsAStartOnThisMac() {
        var b = Board()
        var p = BoardProject(name: "luna-notch"); p.monthBudgetUSD = 5
        b.projects = [p]
        var t = task(); t.projectId = p.id
        var run = BoardRun(id: UUID(), agentSessionId: nil, kind: .claudeCode, startedAt: now)
        run.spend = [BoardSpend(at: now, usd: 3.1), BoardSpend(at: now.addingTimeInterval(-3 * 86400), usd: 2.0)]
        t.runs = [run]
        b.tasks = [t]
        #expect(BoardBudget.month(p, board: b, now: now)?.spent == 5.1)
        #expect(BoardBudget.refusal(t, board: b, now: now)?.hasPrefix("luna-notch's budget for the month is spent: $5.10 of $5") == true)
        b.projects[0].monthBudgetUSD = nil
        #expect(BoardBudget.refusal(t, board: b, now: now) == nil, "none by default")
    }
}
