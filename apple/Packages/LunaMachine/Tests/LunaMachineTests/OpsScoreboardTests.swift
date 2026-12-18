import Foundation
import Testing
@testable import LunaMachine

@Suite struct OpsScoreboardTests {
    private func metrics(_ scoreboard: String?) -> String {
        #"{"since":"2026-11-24T00:00:00Z","until":"x""# + (scoreboard.map { #","scoreboard":\#($0)"# } ?? "") + "}"
    }

    @Test func theWholeShapeReads() throws {
        let m: OpsMetrics = try opsRead(metrics(#"""
        {"timeToPr":{"open":1,"bySize":[
           {"size":"S","tasks":2,"wallMinutes":{"median":600,"p90":700},"machineMinutes":{"median":475,"p90":520},"targetMinutes":30,"metTarget":0,"helperCalls":3,"helperCostUsd":0.42},
           {"size":"M","tasks":4,"wallMinutes":{"median":200,"p90":300},"machineMinutes":{"median":119,"p90":150},"targetMinutes":120,"metTarget":2}]},
         "passRate":[{"stage":"implementing","runs":117,"passed":44,"failed":57,"aborted":16,"passRate":0.38,"medianRunsPerTask":13,"passedMinutes":450.5,"notPassedMinutes":1152}],
         "failures":[{"stage":"implementing","causes":[{"cause":"sweep","count":20,"minutes":238},{"cause":"scope","count":15,"minutes":633.5}]}],
         "helpers":[{"client":"verifying","calls":12,"failed":1,"minutes":9.5,"costUsd":1.25},{"client":null,"calls":2,"failed":0,"minutes":1,"costUsd":0}]}
        """#))
        let board = try #require(m.scoreboard)
        #expect(board.timeToPr.open == 1 && board.timeToPr.bySize.count == 2)
        let s = board.timeToPr.bySize[0]
        #expect(s.size == "S" && s.tasks == 2 && s.machineMinutes.median == 475 && s.machineMinutes.p90 == 520 && s.wallMinutes.median == 600)
        #expect(s.targetMinutes == 30 && s.metTarget == 0 && s.helperCalls == 3 && s.helperCostUsd == 0.42)
        #expect(board.timeToPr.bySize[1].helperCalls == nil)
        let stage = board.passRate[0]
        #expect(stage.stage == "implementing" && stage.runs == 117 && (stage.passed, stage.failed, stage.aborted) == (44, 57, 16))
        #expect(stage.passRate == 0.38 && stage.medianRunsPerTask == 13 && stage.passedMinutes == 450.5 && stage.notPassedMinutes == 1152)
        #expect(board.failures[0].causes.map(\.cause) == ["sweep", "scope"] && board.failures[0].causes[1].minutes == 633.5)
        #expect(board.helpers.map(\.client) == ["verifying", nil] && board.helpers[0].costUsd == 1.25 && board.helpers[0].failed == 1)
    }

    @Test func aMachineWithoutOneSendsNone() throws {
        let m: OpsMetrics = try opsRead(metrics(nil))
        #expect(m.scoreboard == nil)
        let bad: OpsMetrics = try opsRead(metrics("5"))
        #expect(bad.scoreboard == nil && bad.since == "2026-11-24T00:00:00Z")
    }

    @Test func anEmptyOneIsEmpty() throws {
        let m: OpsMetrics = try opsRead(metrics("{}"))
        #expect(m.scoreboard?.isEmpty == true)
        let none: OpsMetrics = try opsRead(metrics(#"{"timeToPr":{"open":0,"bySize":[]},"passRate":[],"failures":[]}"#))
        #expect(none.scoreboard?.isEmpty == true && none.scoreboard?.helpers == [])
        let open: OpsMetrics = try opsRead(metrics(#"{"timeToPr":{"open":2,"bySize":[]},"passRate":[],"failures":[]}"#))
        #expect(open.scoreboard?.isEmpty == false)
    }

    /// A null median, a cause or a size this app doesn't know, a count that is not a number, a row with no stage: each is read alone.
    @Test func aPartialOneReadsWhatItCan() throws {
        let m: OpsMetrics = try opsRead(metrics(#"""
        {"timeToPr":{"open":"x","bySize":[
           {"size":"XXL","tasks":1,"wallMinutes":{"median":null,"p90":null},"machineMinutes":{"median":null,"p90":null},"targetMinutes":null,"metTarget":null},
           {"size":null,"tasks":3,"machineMinutes":{"median":12,"p90":null}},
           {"size":"S","tasks":"many"}]},
         "passRate":[{"stage":"triage","runs":3,"passed":3,"failed":0,"aborted":0,"passRate":null,"medianRunsPerTask":null,"passedMinutes":1,"notPassedMinutes":0},{"runs":1}],
         "failures":[{"stage":"verifying","causes":[{"cause":"gremlins","count":2,"minutes":5},{"cause":"git","count":"x"}]},{"stage":"e2e","causes":"none"}]}
        """#))
        let board = try #require(m.scoreboard)
        #expect(board.timeToPr.open == 0)
        #expect(board.timeToPr.bySize.map(\.size) == ["XXL", nil, "S"] && board.timeToPr.bySize[2].tasks == 0)
        #expect(board.timeToPr.bySize[0].machineMinutes.median == nil && board.timeToPr.bySize[0].targetMinutes == nil)
        #expect(board.timeToPr.bySize[1].machineMinutes.median == 12 && board.timeToPr.bySize[1].wallMinutes.median == nil)
        #expect(board.passRate.map(\.stage) == ["triage"] && board.passRate[0].passRate == nil && board.passRate[0].medianRunsPerTask == nil)
        #expect(board.failures.map(\.stage) == ["verifying", "e2e"])
        #expect(board.failures[0].causes.map(\.cause) == ["gremlins"] && board.failures[1].causes.isEmpty)
        #expect(board.helpers.isEmpty)
    }
}
