#if !APPSTORE
import Foundation
import Testing
import LunaMachine
@testable import Luna

@Suite struct FloorChartsTests {
    private func read<T: Decodable>(_ json: String) throws -> T { try JSONDecoder().decode(T.self, from: Data(json.utf8)) }

    private func metrics(_ extra: String = "") throws -> OpsMetrics {
        try read(#"{"since":"x","until":"y","tasks":{"created":12,"closed":9,"open":4,"waitingOnYou":2,"running":3,"queued":1}\#(extra)}"#)
    }

    @Test func stagesAreInThePipelinesOrderWithTheirSpread() throws {
        let m = try metrics(#","cycleTimeMs":{"perStage":{"verifying":{"median":60000,"p90":240000,"runs":5},"implementing":{"median":600000,"p90":1800000,"runs":4},"zebra":{"median":1000},"planning":{"p90":5}}},"cost":{"byStage":{"implementing":3.5}}"#)
        let spreads = FloorCharts.stages(m)
        #expect(spreads.map(\.id) == ["implementing", "verifying", "zebra"], "a stage with no median has nothing to draw; one the order doesn't know is last")
        #expect(spreads[0].label == "Build" && spreads[0].median == 600_000 && spreads[0].p90 == 1_800_000 && spreads[0].runs == 4 && spreads[0].costUsd == 3.5)
        #expect(spreads[1].label == "Verify" && spreads[2].label == "Zebra")
        #expect(FloorCharts.stages(nil).isEmpty)
    }

    @Test func gatesAreLongestFirstAndNamedWithoutAwaiting() throws {
        let m = try metrics(#","gates":{"answered":106,"withinSla":0.97,"waitMs":{"awaiting_approval":{"median":192000,"p90":600000},"awaiting_answers":{"median":84000},"awaiting_setup":{"median":1740000,"p90":3600000},"awaiting_ship":{}}}"#)
        let gates = FloorCharts.gates(m)
        #expect(gates.map(\.label) == ["Setup", "Approval", "Answers"])
        #expect(gates[2].p90 == nil)
    }

    @Test func firstPassNamesTheStagesTheBoardUses() throws {
        let m = try metrics(#","firstPassRate":{"verifying":0.33,"ci_watch":1,"implementing":0.43,"planning":null}"#)
        let rates = FloorCharts.firstPass(m)
        #expect(rates.map(\.label) == ["Build", "Verify", "CI"])
        #expect(rates.map(\.value) == [0.43, 0.33, 1])
    }

    @Test func reasonsTakeTheirCountAndReadAsPlainText() {
        let reasons = FloorCharts.reasons(["3× the image could not be built: ------ &gt; [2/3] COPY a b", "2× stage loop crashed", "no count here"])
        #expect(reasons == [.init(count: 3, text: "the image could not be built: ------ > [2/3] COPY a b"), .init(count: 2, text: "stage loop crashed"), .init(count: 1, text: "no count here")])
    }

    @Test func flowPillsSayTheCountsAndMarkWhatWaitsOnYou() throws {
        let m = try metrics(#","gates":{"answered":106,"withinSla":0.97},"queue":{"depth":1,"utilisation":0.75}"#)
        let pills = FloorCharts.flow(m)
        #expect(pills.map(\.label) == ["Created", "Closed", "Running", "Queued", "Needs you", "Slots in use", "Gates in time"])
        #expect(pills.map(\.value) == ["12", "9", "3", "1", "2", "75%", "97% of 106"])
        #expect(pills.first { $0.label == "Needs you" }?.waits == true && pills.filter(\.waits).count == 1)
        #expect(FloorCharts.flow(nil).isEmpty)
    }

    @Test func spreadTilesPlaceTheMedianOnItsP90() throws {
        let m = try metrics(#","cycleTimeMs":{"task":{"median":32400000,"p90":118800000}},"retries":{"perTask":{"median":0,"p90":3}},"cost":{"perTaskUsd":{"median":3.8}}"#)
        let tiles = FloorCharts.spreads(m)
        #expect(tiles.map(\.label) == ["Cycle time", "Retries a ticket", "Cost a ticket"])
        #expect(tiles[0].median == "9 h" && tiles[0].p90 == "33 h" && abs((tiles[0].fraction ?? 0) - 32_400_000 / 118_800_000) < 0.0001)
        #expect(tiles[1].median == "0" && tiles[1].fraction == 0)
        #expect(tiles[2].median == "$3.80" && tiles[2].p90 == OpsNumbers.none && tiles[2].fraction == nil)
    }

    @Test func qualityKeepsDaysWithoutARateOffTheLineAndAveragesTheRest() throws {
        let series: OpsSeries = try read(#"{"days":[{"day":"2026-12-02","closed":1,"waitingOnYou":0,"escalated":2,"firstPassRate":0.5,"costUsd":0,"byRepo":[],"byEngine":[]},{"day":"2026-12-01","closed":1,"waitingOnYou":0,"escalated":0,"firstPassRate":1,"costUsd":0,"byRepo":[],"byEngine":[]},{"day":"2026-12-03","closed":0,"waitingOnYou":0,"escalated":1,"costUsd":0,"byRepo":[],"byEngine":[]}],"hours":[]}"#)
        let q = FloorCharts.quality(series.days)
        #expect(q.days.map(\.day) == ["2026-12-01", "2026-12-02", "2026-12-03"])
        #expect(q.days.map(\.firstPass) == [1, 0.5, nil] && q.days.map(\.escalated) == [0, 2, 1])
        #expect(q.mean == 0.75 && q.escalated == 3)
        #expect(FloorCharts.quality([]).mean == nil)
    }

    @Test func runPointsNeedATimeAndADuration() throws {
        let runs: OpsRecentRuns = try read(#"{"runs":[{"id":"a","stage":"verifying","outcome":"passed","startedAt":"2026-12-01T10:00:00.000Z","durationMs":120000,"costUsd":0.4},{"id":"b","stage":"implementing","outcome":"failed","startedAt":"2026-12-01T11:00:00Z","durationMs":600000},{"id":"c","stage":"x","outcome":"passed"},{"id":"d","stage":"x","outcome":"passed","startedAt":"nope","durationMs":1}]}"#)
        let points = FloorCharts.runPoints(runs.runs)
        #expect(points.map(\.id) == ["a", "b"])
        #expect(points[0].minutes == 2 && points[0].costUsd == 0.4 && points[0].stage == "Verify")
        #expect(points[1].costUsd == 0 && points[1].outcome == .failed)
    }

    @Test func repoCardsAreTheBusiestFirstAndTheQuietOnesAreNamedOnly() throws {
        let byRepo: [OpsMetrics.ByRepo] = try read(#"[{"repo":"/w/api","tasks":{"created":1,"closed":2,"open":1,"waitingOnYou":0,"running":0,"queued":0},"escalationRate":0.5,"firstPassVerifying":0,"costUsd":26.53},{"repo":"/w/web","tasks":{"created":1,"closed":11,"open":6,"waitingOnYou":1,"running":0,"queued":0},"escalationRate":0.35,"firstPassVerifying":0.4,"costUsd":103.67},{"repo":"/w/notch","tasks":{"created":0,"closed":0,"open":52,"waitingOnYou":0,"running":0,"queued":0},"costUsd":0},{"repo":"/w/orc","tasks":{"created":0,"closed":0,"open":0,"waitingOnYou":0,"running":0,"queued":0},"costUsd":0}]"#)
        let rows = OpsFloorRepo.rows(byRepo, [])
        let cards = FloorCharts.repoCards(rows)
        #expect(cards.active.map(\.name) == ["web", "api", "notch"], "most spent first; open work keeps a repository on a card")
        #expect(abs(cards.active[0].share - 103.67 / 130.2) < 0.0001 && cards.active[2].share == 0)
        #expect(cards.active[0].needsYou == 1 && cards.active[0].firstPass == 0.4)
        #expect(cards.quiet.map(\.name) == ["orc"])
    }

    @Test func aDayOfTheStackedChartAveragesOverTheRange() {
        let d = Date(timeIntervalSince1970: 0)
        var stacked = OpsCharts.Stacked(names: ["a"])
        stacked.rows = [.init(date: d, day: "1", series: "a", value: 4), .init(date: d.addingTimeInterval(86400), day: "2", series: "a", value: 2), .init(date: d.addingTimeInterval(86400), day: "2", series: OpsCharts.other, value: 3)]
        #expect(FloorCharts.dailyMean(stacked) == 4.5)
        #expect(FloorCharts.dailyMean(.init()) == nil)
    }
}
#endif
