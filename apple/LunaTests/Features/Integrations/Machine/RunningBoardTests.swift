#if !APPSTORE
import Foundation
import Testing
import LunaMachine
@testable import Luna

@Suite struct RunningBoardTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func row(_ id: String, _ title: String, key: String? = nil, column: MachineColumn = .build, since: TimeInterval? = nil,
                     spent: Double? = nil, ceiling: Double? = nil) -> RunningBoard.Row {
        RunningBoard.Row(id: id, key: key, title: title, project: nil, column: column, since: since.map { now.addingTimeInterval(-$0) },
                         activity: nil, activityAt: nil, phase: nil, spentUsd: spent, ceilingUsd: ceiling, wait: nil)
    }

    @Test func theLongestRunningIsFirstAndOneWithoutAStartIsLast() {
        let rows = [row("a", "Alpha", since: 60), row("b", "Beta"), row("c", "Gamma", since: 3600), row("d", "Delta")]
        #expect(RunningBoard.ordered(rows, matching: "").map(\.id) == ["c", "a", "b", "d"])
    }

    @Test func theSearchFindsATitleOrAKey() {
        let rows = [row("a", "Retry the webhook", key: "API-12"), row("b", "Refunds", key: "WEB-3")]
        #expect(RunningBoard.ordered(rows, matching: "webhook").map(\.id) == ["a"])
        #expect(RunningBoard.ordered(rows, matching: "web-3").map(\.id) == ["b"])
    }

    @Test func barsRunFromTheStageStartToNowAndNeedAStart() {
        let bars = RunningBoard.bars([row("a", "Alpha", key: "API-1", column: .verify, since: 600), row("b", "Beta")], now: now)
        #expect(bars.count == 1)
        #expect(bars[0].id == "a" && bars[0].label == "API-1" && bars[0].start == now.addingTimeInterval(-600) && bars[0].end == now && bars[0].stage == "Verify")
        let ahead = RunningBoard.bars([row("x", "Clock ahead", since: -30)], now: now)
        #expect(ahead[0].start == now, "a start the Mac's clock puts in the future is drawn from now")
    }

    @Test func theStepsAreThePipelinesAndAColumnOutsideThemHasNone() {
        #expect(RunningBoard.steps.map(\.rawValue) == ["Plan", "Build", "Verify", "Evidence", "Ship"])
        #expect(RunningBoard.step(.verify) == 2 && RunningBoard.step(.triage) == nil)
    }

    @Test func spendIsAShareOfTheCeilingCappedAtFull() {
        #expect(RunningBoard.spend(row("a", "A", spent: 1, ceiling: 4)) == 0.25)
        #expect(RunningBoard.spend(row("a", "A", spent: 9, ceiling: 4)) == 1)
        #expect(RunningBoard.spend(row("a", "A", spent: 1)) == nil && RunningBoard.spend(row("a", "A", spent: 1, ceiling: 0)) == nil)
    }

    @Test func elapsedIsShortAndSaysNothingWithoutAStart() {
        #expect(RunningBoard.elapsed(now.addingTimeInterval(-150), now: now) == "2.5 m")
        #expect(RunningBoard.elapsed(nil, now: now) == nil)
        #expect(RunningBoard.elapsed(now.addingTimeInterval(30), now: now) == "0 ms")
    }
}
#endif
