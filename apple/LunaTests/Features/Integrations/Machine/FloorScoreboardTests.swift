#if !APPSTORE
import Foundation
import Testing
import LunaMachine
@testable import Luna

@Suite struct FloorScoreboardTests {
    private func board(_ json: String = FloorScoreboardTests.sample) throws -> OpsScoreboard {
        try JSONDecoder().decode(OpsScoreboard.self, from: Data(json.utf8))
    }

    private static let sample = #"""
    {"timeToPr":{"open":1,"bySize":[
       {"size":"L","tasks":3,"wallMinutes":{"median":300,"p90":400},"machineMinutes":{"median":171,"p90":230},"targetMinutes":240,"metTarget":2},
       {"size":"S","tasks":2,"wallMinutes":{"median":600,"p90":700},"machineMinutes":{"median":475,"p90":520},"targetMinutes":30,"metTarget":0},
       {"size":"XL","tasks":0,"wallMinutes":{"median":null,"p90":null},"machineMinutes":{"median":null,"p90":null},"targetMinutes":null,"metTarget":null},
       {"size":"M","tasks":4,"wallMinutes":{"median":200,"p90":300},"machineMinutes":{"median":119,"p90":150},"targetMinutes":120,"metTarget":2}]},
     "passRate":[
       {"stage":"e2e","runs":15,"passed":15,"failed":0,"aborted":0,"passRate":1,"medianRunsPerTask":2,"passedMinutes":30,"notPassedMinutes":0},
       {"stage":"verifying","runs":64,"passed":14,"failed":25,"aborted":25,"passRate":0.22,"medianRunsPerTask":6,"passedMinutes":342,"notPassedMinutes":1272},
       {"stage":"implementing","runs":117,"passed":44,"failed":57,"aborted":16,"passRate":0.38,"medianRunsPerTask":13,"passedMinutes":450,"notPassedMinutes":1152},
       {"stage":"reviewing","runs":34,"passed":33,"failed":1,"aborted":0,"passRate":0.97,"medianRunsPerTask":1,"passedMinutes":60,"notPassedMinutes":6},
       {"stage":"shipping","runs":30,"passed":22,"failed":8,"aborted":0,"passRate":0.73,"medianRunsPerTask":null,"passedMinutes":40,"notPassedMinutes":6}],
     "failures":[
       {"stage":"verifying","causes":[{"cause":"aborted","count":25,"minutes":246},{"cause":"check_command","count":11,"minutes":824},{"cause":"other","count":10,"minutes":136},{"cause":"escalated","count":2,"minutes":53},{"cause":"model_call","count":1,"minutes":4},{"cause":"schema","count":1,"minutes":10}]},
       {"stage":"implementing","causes":[{"cause":"sweep","count":20,"minutes":238},{"cause":"aborted","count":16,"minutes":219},{"cause":"scope","count":15,"minutes":633},{"cause":"escalated","count":14,"minutes":27},{"cause":"uncommitted","count":4,"minutes":18},{"cause":"git","count":3,"minutes":2},{"cause":"other","count":1,"minutes":11}]},
       {"stage":"shipping","causes":[{"cause":"git","count":8,"minutes":6}]}],
     "helpers":[{"client":"implementing","calls":4,"failed":1,"minutes":3,"costUsd":0.5},{"client":null,"calls":9,"failed":0,"minutes":2,"costUsd":1.25}]}
    """#

    @Test func minutesReadAsAPersonSaysThem() {
        #expect(FloorScoreboard.minutes(28) == "28 min")
        #expect(FloorScoreboard.minutes(119) == "1 h 59 min")
        #expect(FloorScoreboard.minutes(475) == "7 h 55 min")
        #expect(FloorScoreboard.minutes(120) == "2 h")
        #expect(FloorScoreboard.minutes(0) == "0 min")
        #expect(FloorScoreboard.minutes(59.6) == "1 h", "rounded before it is split")
        #expect(FloorScoreboard.minutes(nil) == "–" && FloorScoreboard.minutes(.nan) == "–" && FloorScoreboard.minutes(-3) == "–")
    }

    @Test func timeLostReadsInHoursFromAnHourOn() {
        #expect(FloorScoreboard.spent(1152) == "19.2 h")
        #expect(FloorScoreboard.spent(450) == "7.5 h")
        #expect(FloorScoreboard.spent(120) == "2 h")
        #expect(FloorScoreboard.spent(45) == "45 min")
        #expect(FloorScoreboard.spent(0) == "0 min")
    }

    @Test func aSizeIsMetOverOrWithoutATarget() {
        #expect(FloorScoreboard.state(median: 119, target: 120) == .met)
        #expect(FloorScoreboard.state(median: 120, target: 120) == .met)
        #expect(FloorScoreboard.state(median: 475, target: 30) == .over)
        #expect(FloorScoreboard.state(median: 475, target: nil) == .noTarget)
        #expect(FloorScoreboard.state(median: nil, target: 30) == .noTarget, "nothing to compare")
    }

    @Test func aStageIsNamedAsTheFloorNamesIt() {
        #expect(FloorScoreboard.stageLabel("implementing") == FloorCharts.stageName("implementing"))
        #expect(["implementing", "verifying", "test_design", "reviewing", "ci_watch", "e2e", "reviewing_memory", "setup"].map(FloorScoreboard.stageLabel)
            == ["Build", "Verify", "Test design", "Review", "CI", "E2E", "Memory review", "Setup"])
        #expect(FloorScoreboard.stageLabel("brand_new") == "Brand new")
    }

    @Test func eachCauseHasPlainWords() {
        let causes = ["sweep", "scope", "uncommitted", "check_command", "git", "max_turns", "schema", "model_call", "review_findings", "aborted", "escalated", "other"]
        #expect(causes.map(FloorScoreboard.causeLabel) == [
            "Regression sweep", "Scope check", "Files left uncommitted", "A check failed", "Git", "Ran out of turns",
            "Answer off the schema", "The model call failed", "The review found problems", "Stopped by a restart", "Sent to a person", "Other"])
        #expect(FloorScoreboard.causeLabel("disk_full") == "Disk full", "a cause the app doesn't know is still readable")
    }

    @Test func thePassRateBandIsTheOwnersTarget() {
        #expect(FloorScoreboard.passTarget == 0.7)
        #expect(FloorScoreboard.band(0.7) == .reached && FloorScoreboard.band(1) == .reached)
        #expect(FloorScoreboard.band(0.69) == .short && FloorScoreboard.band(0) == .short)
        #expect(FloorScoreboard.band(nil) == .unknown)
    }

    @Test func sizesAreTilesInOrderAndOnlyThoseWithTasks() throws {
        let tiles = FloorScoreboard.sizeTiles(try board())
        #expect(tiles.map(\.size) == ["S", "M", "L"], "XL has no task; S, M, L in their order")
        let s = tiles[0], m = tiles[1], l = tiles[2]
        #expect(s.value == "7 h 55 min" && s.detail == "target 30 min · 0 of 2 met" && s.state == .over && s.stateWord == "Over target")
        #expect(m.value == "1 h 59 min" && m.detail == "target 2 h · 2 of 4 met" && m.state == .met && m.stateWord == "Within target")
        #expect(l.value == "2 h 51 min" && l.detail == "target 4 h · 2 of 3 met" && l.state == .met)
        #expect(s.label == "Size S: median 7 h 55 min of machine time, target 30 min, 0 of 2 tickets met it. Over target.")
    }

    @Test func aSizeWithNoTargetShowsItsTimeAndNoState() throws {
        let json = #"{"timeToPr":{"open":0,"bySize":[{"size":"XL","tasks":2,"machineMinutes":{"median":300,"p90":null},"targetMinutes":null,"metTarget":null},{"size":null,"tasks":1,"machineMinutes":{"median":null,"p90":null}},{"size":"XS","tasks":1,"machineMinutes":{"median":5,"p90":null},"targetMinutes":null},{"size":"XXL","tasks":1}]}}"#
        let tiles = FloorScoreboard.sizeTiles(try board(json))
        #expect(tiles.map(\.size) == ["XS", "XL", "XXL", "No size"], "an unknown size keeps its name; no size is last")
        #expect(tiles[1].value == "5 h" && tiles[1].detail == "no target · 2 tickets" && tiles[1].state == .noTarget && tiles[1].stateWord == nil)
        #expect(tiles[3].value == "–" && tiles[3].detail == "no target · 1 ticket")
        #expect(tiles[1].label == "Size XL: median 5 h of machine time, no target, 2 tickets.")
    }

    @Test func ticketsWithNoPullRequestAreAQuietLine() {
        #expect(FloorScoreboard.openLine(1) == "1 ticket has no pull request yet")
        #expect(FloorScoreboard.openLine(3) == "3 tickets have no pull request yet")
        #expect(FloorScoreboard.openLine(0) == nil)
    }

    @Test func stagesAreMostTimeLostFirst() throws {
        let rows = FloorScoreboard.stageRows(try board())
        #expect(rows.map(\.stage) == ["verifying", "implementing", "reviewing", "shipping", "e2e"], "ties on time lost: more runs first")
        let v = rows[0]
        #expect(v.label == "Verify" && v.rate == 0.22 && v.rateText == "22%" && v.band == .short)
        #expect(v.runsPerTask == "6" && v.lost == "21.2 h" && v.runs == 64)
        #expect(rows[1].runsPerTask == "13" && rows[1].lost == "19.2 h" && rows[1].band == .short)
        #expect(rows[3].runsPerTask == "–" && !rows[3].sentence.contains("Median") && rows[3].band == .reached && rows[4].lost == "0 min")
        #expect(v.sentence == "Verify: 22% of 64 runs passed, below the 70% target. Median 6 runs a ticket. 21.2 h in runs that did not pass.")
        #expect(rows[4].sentence == "E2E: 100% of 15 runs passed, at or above the 70% target. Median 2 runs a ticket. 0 min in runs that did not pass.")
    }

    @Test func aStageWithNoRateSaysSo() throws {
        let json = #"{"passRate":[{"stage":"triage","runs":0,"passed":0,"failed":0,"aborted":0,"passRate":null,"medianRunsPerTask":null,"passedMinutes":0,"notPassedMinutes":0}]}"#
        let row = try #require(FloorScoreboard.stageRows(try board(json)).first)
        #expect(row.rateText == "–" && row.band == .unknown && row.sentence == "Triage: no run passed, failed or stopped yet. 0 min in runs that did not pass.")
    }

    @Test func theTopThreeStagesShowTheirCausesByMinutes() throws {
        let lost = FloorScoreboard.lostStages(try board())
        #expect(lost.map(\.stage) == ["verifying", "implementing", "shipping"], "reviewing lost as much as shipping but names no cause")
        let v = lost[0]
        #expect(v.label == "Verify" && v.lost == "21.2 h")
        #expect(v.causes.map(\.label) == ["A check failed", "Stopped by a restart", "Other", "Sent to a person", "Answer off the schema"])
        #expect(v.causes[0].count == 11 && v.causes[0].minutes == "13 h 44 min")
        #expect(v.causes[0].share > 0.6 && v.causes[0].share < 0.7 && v.causes[4].share < 0.01)
        #expect(v.more == "1 more cause · 4 min")
        #expect(v.causes[0].sentence == "A check failed: 11 runs, 13 h 44 min lost, 65% of Verify's lost time.")
        #expect(lost[1].causes.first?.label == "Scope check" && lost[1].more == "2 more causes · 13 min")
        #expect(lost[2].more == nil && lost[2].causes.map(\.label) == ["Git"])
    }

    @Test func aStageWithNoTimeLostIsLeftOut() throws {
        let json = #"{"passRate":[{"stage":"e2e","runs":3,"passed":3,"failed":0,"aborted":0,"passRate":1,"passedMinutes":3,"notPassedMinutes":0}],"failures":[{"stage":"e2e","causes":[]}]}"#
        #expect(FloorScoreboard.lostStages(try board(json)).isEmpty)
    }

    @Test func helpersAreOneLineEachMostCostlyFirst() throws {
        let rows = FloorScoreboard.helperRows(try board())
        #expect(rows.map(\.label) == ["Other", "Build"])
        #expect(rows[0].calls == "9 calls" && rows[0].failed == "0 failed" && rows[0].cost == "$1.25")
        #expect(rows[1].calls == "4 calls" && rows[1].failed == "1 failed" && rows[1].sentence == "Build: 4 calls, 1 failed, $0.50.")
        #expect(FloorScoreboard.helperRows(try board("{}")).isEmpty)
    }

    @Test func theSectionHidesOrNotesOrDraws() throws {
        func metrics(_ extra: String) throws -> OpsMetrics { try JSONDecoder().decode(OpsMetrics.self, from: Data(#"{"since":"x","until":"y"\#(extra)}"#.utf8)) }
        #expect(FloorScoreboard.showing(nil) == .hidden)
        #expect(FloorScoreboard.showing(try metrics("")) == .older, "an older Harness sends none")
        #expect(FloorScoreboard.showing(try metrics(#","scoreboard":{"timeToPr":{"open":0,"bySize":[]},"passRate":[],"failures":[]}"#)) == .empty)
        #expect(FloorScoreboard.showing(try metrics(#","scoreboard":{"timeToPr":{"open":2,"bySize":[]}}"#)) == .board)
    }
}
#endif
