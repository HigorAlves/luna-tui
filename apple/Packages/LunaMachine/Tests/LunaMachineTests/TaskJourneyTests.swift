import Foundation
import Testing
@testable import LunaMachine

struct TaskTimesTests {
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }

    private static let spans: [(Int, String)] = [(0, "<1m"), (40_000, "<1m"), (60_000, "1m"), (1_680_000, "28m"), (23_100_000, "6h 25m"), (64_800_000, "18h"), (90_000_000, "1d 1h"),
                                                 (172_800_000, "2d"), (259_500_000, "3d")]
    @Test(arguments: spans)
    func aSpanIsItsTwoLargestUnits(_ ms: Int, _ words: String) {
        #expect(TaskTimes.span(ms) == words)
    }

    @Test func aClockIsTheHourAndADayAddsItsName() {
        #expect(TaskTimes.hour("2026-12-01T09:12:30.000Z", calendar: utc) == "09:12")
        #expect(TaskTimes.day("2026-12-01T09:12:30.000Z", calendar: utc) == "Tue 09:12")
        #expect(TaskTimes.hour("garbage", calendar: utc) == nil)
    }

    @Test func aRangeNamesTheSecondDayOnlyWhenItIsAnother() {
        #expect(TaskTimes.range("2026-12-01T09:12:00.000Z", "2026-12-01T09:40:00.000Z", calendar: utc) == "Tue 09:12 → 09:40")
        #expect(TaskTimes.range("2026-12-01T16:05:00.000Z", "2026-12-02T10:06:00.000Z", calendar: utc) == "Tue 16:05 → Wed 10:06")
        #expect(TaskTimes.range("2026-12-02T10:06:00.000Z", nil, calendar: utc) == "Wed 10:06 → now")
    }
}

struct TaskJourneyTests {
    private func steps(_ key: String, column: MachineColumn) throws -> [TaskJourney.Step] { TaskJourney.steps(try TaskViewFixture.timeline(key), column: column) }

    @Test func itIsAlwaysTheMachinesEightStages() throws {
        #expect(TaskJourney.stages == ["Intake", "Triage", "Plan", "Build", "Verify", "Evidence", "Ship", "Done"])
        #expect(try steps("ATL-3", column: .build).map(\.stage) == TaskJourney.stages)
        #expect(TaskJourney.steps(nil, column: .intake).map(\.stage) == TaskJourney.stages)
    }

    @Test func theCurrentStageIsNowThePassedAreDoneWithTheirTimeAndTheRestAreNext() throws {
        let all = try TaskViewFixture.timeline("ATL-2")
        let s = TaskJourney.steps(all, column: .plan)
        #expect(s.map(\.state) == [.done, .done, .now, .next, .next, .next, .next, .next])
        #expect(s[0].time == "25m" && s[2].time?.hasSuffix("now") == true && s[3].time == nil)
    }

    @Test func aStageGoneThroughTwiceIsOneStepWithBothTimes() throws {
        let t = try TaskViewFixture.timeline("LED-3")
        let s = TaskJourney.steps(t, column: .ship)
        let verify = try #require(s.first { $0.stage == "Verify" })
        let both = t.stages.filter { $0.stage == "Verify" }.reduce(0) { $0 + $1.durationMs }
        #expect(verify.state == .done && verify.time == TaskTimes.span(both))
        #expect(s.first { $0.stage == "Ship" }?.state == .now)
    }

    @Test func aFinishedJourneyIsAllDoneAndACancelledOneEndsInDone() throws {
        #expect(try steps("ATL-5", column: .done).allSatisfy { $0.state == .done })
        let cancelled = try steps("LED-4", column: .done)
        #expect(cancelled.filter { $0.state == .done }.map(\.stage).contains("Intake") && cancelled.last?.state == .done)
    }

    @Test func withoutTheTimelineTheColumnPlacesIt() {
        let s = TaskJourney.steps(nil, column: .build)
        #expect(s.map(\.state) == [.done, .done, .done, .now, .next, .next, .next, .next] && s.allSatisfy { $0.time == nil || $0.state == .now })
        #expect(TaskJourney.steps(nil, column: .unknown).allSatisfy { $0.state == .next })
    }

    @Test func aMoveBackLeavesTheStagesAfterTheCurrentOneNext() throws {
        let t = try TaskViewFixture.timeline("REL-3")
        let s = TaskJourney.steps(t, column: .verify)
        #expect(s.first { $0.stage == "Verify" }?.state == .now && s.first { $0.stage == "Build" }?.state == .done)
        #expect(s.first { $0.stage == "Evidence" }?.state == .next)
    }
}

struct TaskTimeWentTests {
    @Test func theFourPartsAreSharesOfTheWallAndAddUp() throws {
        let went = TaskTimeWent(try TaskViewFixture.timeline("ATL-3").totals)
        #expect(went.parts.map(\.kind) == [.agents, .onYou, .waitingForStart, .notTriaged])
        #expect(abs(went.parts.reduce(0) { $0 + $1.share } - 1) < 0.0001)
        #expect(went.wall == TaskTimes.span(try TaskViewFixture.timeline("ATL-3").totals.wallMs))
    }

    @Test func aPartOfNothingIsLeftOut() {
        let went = TaskTimeWent(.init(agentsMs: 10, onYouMs: 0, waitingForStartMs: 0, notTriagedMs: 10, wallMs: 20))
        #expect(went.parts.map(\.kind) == [.agents, .notTriaged])
        #expect(TaskTimeWent(.init(agentsMs: 0, onYouMs: 0, waitingForStartMs: 0, notTriagedMs: 0, wallMs: 0)).parts.isEmpty)
    }

    @Test func byStageSharesAreOfTheLongestAndAStageGoneThroughTwiceIsSummed() throws {
        let rows = TaskTimeWent.byStage(try TaskViewFixture.timeline("LED-3"))
        #expect(rows.map(\.stage) == ["Intake", "Triage", "Plan", "Build", "Verify", "Evidence", "Ship"])
        #expect(rows.map(\.share).max() == 1)
        let build = try #require(rows.first { $0.stage == "Build" })
        #expect(build.time == TaskTimes.span(rows.isEmpty ? 0 : try TaskViewFixture.timeline("LED-3").stages.filter { $0.stage == "Build" }.reduce(0) { $0 + $1.durationMs }))
    }
}

struct TaskTabsTests {
    private func ticket(_ state: String, _ more: [String: WireValue] = [:]) -> MachineTicket { TicketFixture.ticket(["state": .string(state)].merging(more) { $1 }) }

    @Test func theDetailThenTheDesignsFiveAreAlwaysFirstInItsOrder() throws {
        let rail = TicketSection.rail(try TaskViewFixture.ticket("ATL-1"), try TaskViewFixture.detail("ATL-1"))
        #expect(Array(rail.prefix(5)) == [.detail, .activity, .runs, .diff, .timeline] && TicketSection.detail.label == "Detail")
        #expect(TicketSection.diff.label == "Changes")
    }

    @Test func aTabThatTheMachineHasNothingForIsNotThere() throws {
        let intake = TicketSection.rail(try TaskViewFixture.ticket("ATL-1"), try TaskViewFixture.detail("ATL-1"))
        #expect(intake == [.detail, .activity, .runs, .diff, .timeline])
    }

    @Test func aPlanWaitingIsReviewAndAfterwardsPlan() throws {
        let waiting = TicketSection.rail(try TaskViewFixture.ticket("LED-1"), try TaskViewFixture.detail("LED-1"))
        #expect(waiting.contains(.review) && !waiting.contains(.plan))
        let after = TicketSection.rail(try TaskViewFixture.ticket("ATL-3"), try TaskViewFixture.detail("ATL-3"))
        #expect(after.contains(.plan) && !after.contains(.review))
    }

    @Test func eachExtraShowsOnlyWithItsData() throws {
        let build = TicketSection.rail(try TaskViewFixture.ticket("ATL-3"), try TaskViewFixture.detail("ATL-3"))
        #expect(build == [.detail, .activity, .runs, .diff, .timeline, .plan, .tests, .engines, .stopped])
        let ship = TicketSection.rail(try TaskViewFixture.ticket("LED-3"), try TaskViewFixture.detail("LED-3"))
        #expect(ship.contains(.pr) && ship.contains(.evidence) && ship.contains(.result) && ship.contains(.tests))
        let triage = TicketSection.rail(try TaskViewFixture.ticket("REL-1"), try TaskViewFixture.detail("REL-1"))
        #expect(triage.contains(.question) && !triage.contains(.tests))
    }

    @Test func theDigitsFollowTheTabsPresent() throws {
        let rail = TicketSection.rail(try TaskViewFixture.ticket("ATL-3"), try TaskViewFixture.detail("ATL-3"))
        #expect(TicketSection.digit(1, in: rail) == .detail && TicketSection.digit(2, in: rail) == .activity && TicketSection.digit(6, in: rail) == .plan && TicketSection.digit(8, in: rail) == .engines && TicketSection.digit(9, in: rail) == .stopped && TicketSection.digit(10, in: rail) == nil)
        #expect(TicketSection.stopped.step(1, in: rail) == .detail && TicketSection.detail.step(-1, in: rail) == .stopped)
    }

    private static let openings: [(String, TicketSection)] = [("awaiting_approval", .review), ("awaiting_test_check", .tests), ("awaiting_design", .design), ("escalated", .stopped),
                                                             ("awaiting_answers", .question), ("awaiting_ship", .result), ("closed", .result), ("implementing", .detail), ("draft", .detail)]
    @Test(arguments: openings)
    func itOpensOnWhatYouCameFor(_ state: String, _ section: TicketSection) {
        #expect(TicketSection.opening(ticket(state)) == section)
    }

    @Test func withoutTheDetailNothingBeyondTheFiveIsHeldBackByTheTicketsState() {
        let rail = TicketSection.rail(ticket("escalated"), nil)
        #expect(Array(rail.prefix(5)) == [.detail, .activity, .runs, .diff, .timeline] && rail.contains(.stopped))
    }
}

struct TaskClocksTests {
    private func now(_ iso: String) -> Date { TaskTimes.date(iso)! }

    @Test func theGateAndTheCycleAreCountedAgainstTheirTargets() throws {
        let lines = TaskClocks.lines(try TaskViewFixture.ticket("ATL-3"), stage: "Build", now: now("2026-12-02T17:30:00.000Z"))
        #expect(lines.map(\.label) == ["Waiting on you", "Created → done"])
        #expect(lines[0].value == "6h 10m of 1d" && lines[0].tone == .plain)
        #expect(lines[1].value == "1d 3h of 4d" && lines[1].tone == .plain)
    }

    @Test func pastItsTargetItIsOverAndNearItIsWarm() throws {
        let ticket = try TaskViewFixture.ticket("ATL-3")
        #expect(TaskClocks.lines(ticket, stage: "Build", now: now("2026-12-03T12:00:00.000Z")).first?.tone == .over)
        #expect(TaskClocks.lines(ticket, stage: "Build", now: now("2026-12-03T06:40:00.000Z")).first?.tone == .warn)
    }

    @Test func aTicketWithNoClocksHasNoLines() { #expect(TaskClocks.lines(TicketFixture.ticket(), stage: nil, now: Date()).isEmpty) }

    @Test func aFinishedTicketsCycleStopsWhereItEnded() {
        let done = TicketFixture.ticket(["createdAt": "2026-11-23T17:00:00.000Z", "completedAt": "2026-11-26T17:00:00.000Z", "sla": ["cycle": ["dueAt": "2026-11-27T17:00:00.000Z", "overdue": false, "targetSecs": 345_600]]])
        #expect(TaskClocks.lines(done, stage: "Done", now: Date()) == [TaskClockLine(label: "Created → done", value: "3d of 4d", tone: .plain)])
    }

    @Test func aTicketWithNoSLAHasNoClockLines() throws { #expect(TaskClocks.lines(try TaskViewFixture.ticket("ATL-5"), stage: "Done", now: Date()).isEmpty) }
}

struct TaskRunWordsTests {
    @Test func anEngineIsNamedForWhoRunsIt() {
        #expect(TaskRunWords.engineName("claude:opus") == "Claude Code" && TaskRunWords.engineName("codex:sol") == "Codex" && TaskRunWords.engineName(nil) == nil)
        #expect(TaskRunWords.engineName("apple") == "Apple Intelligence" && TaskRunWords.engineName("mystery:x") == "mystery:x")
    }

    @Test func aModelIsNamedWithItsVersion() {
        #expect(TaskRunWords.model("claude-opus-5-5") == "Opus 5.5" && TaskRunWords.model("claude-sonnet-5-5") == "Sonnet 5.5" && TaskRunWords.model("gpt-5") == "Gpt 5")
        #expect(TaskRunWords.model("sol") == "Sol" && TaskRunWords.model(nil) == nil)
    }

    @Test func spendIsAgainstItsCeilingWhenItHasOne() {
        #expect(TaskRunWords.spend(1.42, 5) == "$1.42 of $5" && TaskRunWords.spend(9.25, 12.5) == "$9.25 of $12.50" && TaskRunWords.spend(0.4, nil) == "$0.40" && TaskRunWords.spend(nil, 5) == nil)
    }

    @Test func aStageWorkingOnItHasACard() throws {
        let ticket = TicketFixture.ticket(["state": "implementing", "running": true, "spentUsd": 1.42, "budget": ["ceilingUsd": 5], "buildPhase": ["n": 3, "of": 5, "name": "implement"]])
        let detail = TicketSectionTests.detail(["state": "implementing", "running": true], ["stageRuns": [["id": "r", "stage": "implementing", "status": "running", "engine": "claude:opus", "startedAt": "2026-12-02T10:06:00.000Z"]]])
        let card = try #require(TaskRunWords.card(ticket, detail, now: TaskTimes.date("2026-12-02T10:24:00.000Z")!))
        #expect(card == TaskRunWords.Card(lead: "Claude Code is working", rest: "phase 3 of 5, implement", line: "Building · 18m · $1.42 of $5"))
    }

    @Test func aSessionHoldingItAndAQueuedTicketAreSaidAsTheyAre() throws {
        let held = TicketFixture.ticket(["state": "in_session", "execution": "session", "session": ["sessionId": "s", "agent": "codex", "status": "working", "summary": "Writing the test", "costUsd": 0.4]])
        #expect(TaskRunWords.card(held, nil, now: Date())?.lead == "Codex is working" && TaskRunWords.card(held, nil, now: Date())?.line == "Writing the test · $0.40")
        let queued = TicketFixture.ticket(["state": "implementing", "queued": true])
        #expect(TaskRunWords.card(queued, nil, now: Date())?.lead == "The Harness waits for a free slot")
    }

    @Test func nothingWorkingMeansNoCard() { #expect(TaskRunWords.card(TicketFixture.ticket(), nil, now: Date()) == nil) }
}
