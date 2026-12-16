#if !APPSTORE
import Foundation
import Testing
import LunaMachine
@testable import Luna

@Suite struct OpsChartsTests {
    private func read<T: Decodable>(_ json: String) throws -> T { try JSONDecoder().decode(T.self, from: Data(json.utf8)) }

    private func day(_ d: String, closed: Int = 0, waiting: Int = 0, cost: Double = 0, repos: [(String, Int)] = [], engines: [(String?, Double)] = []) -> String {
        let r = repos.map { #"{"repo":"/w/\#($0.0)","closed":\#($0.1),"costUsd":0}"# }.joined(separator: ",")
        let e = engines.map { #"{"engine":\#($0.0.map { "\"\($0)\"" } ?? "null"),"stageRuns":1,"costUsd":\#($0.1)}"# }.joined(separator: ",")
        return #"{"day":"\#(d)","closed":\#(closed),"waitingOnYou":\#(waiting),"escalated":0,"costUsd":\#(cost),"byRepo":[\#(r)],"byEngine":[\#(e)]}"#
    }

    private func series(_ days: [String], hours: String = "[]") throws -> OpsSeries {
        try read(#"{"days":[\#(days.joined(separator: ","))],"hours":\#(hours)}"#)
    }

    @Test func tilesKeepTheMachinesTotalsAndTakeChangeFromTheSeries() throws {
        let s = try series([day("2026-12-01", closed: 2), day("2026-12-02", closed: 2), day("2026-12-03", closed: 3), day("2026-12-04", closed: 3)])
        let metrics: OpsMetrics = try read(#"{"since":"x","until":"y","tasks":{"created":0,"closed":6,"open":1,"waitingOnYou":2,"running":0,"queued":0},"cost":{"totalUsd":4.5}}"#)
        let tiles = OpsCharts.tiles(metrics: metrics, series: s, range: 2)
        #expect(tiles.map(\.id) == ["closed", "needs", "cycle", "escalated", "spent"])
        #expect(tiles[0].value == "6" && tiles[0].change == 50 && tiles[0].changeText == "▲ 50%" && tiles[0].changeTone == .good)
        #expect(tiles[0].spark == [3, 3])
        #expect(tiles[1].needsYou && tiles[4].value == "$4.50")
    }

    @Test func aRiseInWhatNeedsYouIsBadAndMoneyHasNoTone() {
        var needs = OpsCharts.Tile(id: "n", label: "Needs you", value: "4", change: 33, risingIs: .bad, spark: [])
        #expect(needs.changeTone == .bad)
        needs = .init(id: "s", label: "Spent", value: "$1", change: 12, risingIs: .neutral, spark: [])
        #expect(needs.changeTone == .neutral)
        #expect(OpsCharts.Tile(id: "c", label: "Cycle", value: "1 h", change: nil, risingIs: .bad, spark: []).changeText == "no earlier period")
        #expect(OpsCharts.Tile(id: "c", label: "Cycle", value: "1 h", change: 0, risingIs: .good, spark: []).changeText == "no change")
    }

    @Test func tilesWithoutASeriesStillShowTheNumbers() {
        let tiles = OpsCharts.tiles(metrics: nil, series: nil, range: 7)
        #expect(tiles.allSatisfy { $0.change == nil && $0.spark.isEmpty } && tiles[0].value == OpsNumbers.none)
    }

    @Test func theTopReposKeepTheirColorAndTheRestAreOther() throws {
        let s = try series([day("2026-12-01", repos: [("a", 5), ("b", 3), ("c", 2), ("d", 1), ("e", 1)]), day("2026-12-02", repos: [("a", 1)])])
        let stacked = OpsCharts.closedByRepo(s.days, limit: 3)
        #expect(stacked.names == ["a", "b", "c", OpsCharts.other])
        let first = stacked.rows.filter { $0.day == "2026-12-01" }
        #expect(first.first { $0.series == OpsCharts.other }?.value == 2 && first.first { $0.series == "a" }?.value == 5)
        #expect(!stacked.isEmpty)
    }

    @Test func spendIsByEngineWithNamesAPersonReads() throws {
        let s = try series([day("2026-12-01", engines: [("claude:opus", 3), ("codex:gpt", 1), (nil, 0)])])
        let stacked = OpsCharts.spendByEngine(s.days)
        #expect(stacked.names == ["Claude", "Codex"])
        #expect(OpsCharts.engineName(nil) == "No engine" && OpsCharts.engineName("apple:local") == "Apple")
    }

    @Test func aWindowWithNoWorkIsEmpty() throws {
        let s = try series([day("2026-12-01"), day("2026-12-02")])
        #expect(OpsCharts.closedByRepo(s.days).isEmpty && s.compare(range: 7).isEmpty)
    }

    @Test func theHeatmapIgnoresCellsOutsideTheWeek() throws {
        let s = try series([], hours: #"[{"weekday":0,"hour":9,"runs":4},{"weekday":0,"hour":9,"runs":1},{"weekday":9,"hour":1,"runs":3},{"weekday":6,"hour":23,"runs":2}]"#)
        let heat = OpsCharts.heat(s.hours)
        #expect(heat.cells[0][9] == 5 && heat.cells[6][23] == 2 && heat.busiest == 5 && !heat.isEmpty)
        #expect(OpsCharts.heat([]).isEmpty)
    }

    @Test func theEconomyNeverDrawsAMissingFigureAsZero() throws {
        let e: OpsEconomySeries = try read(#"{"days":[{"day":"2026-12-02","tokensSaved":5,"confirmed":1,"contradicted":0},{"day":"2026-12-01","tokensSaved":null,"confirmed":2,"contradicted":1}]}"#)
        #expect(OpsCharts.saved(e).map(\.tokens) == [5])
        #expect(OpsCharts.saved(nil).isEmpty)
        #expect(OpsCharts.facts(e).map(\.series) == ["Confirmed", "Contradicted", "Confirmed", "Contradicted"] && OpsCharts.facts(e)[0].value == 2)
        let undated: OpsEconomySeries = try read(#"{"days":[{"day":"2026-12-01","tokensSaved":null,"confirmed":null,"contradicted":null,"execTokens":900,"overheadTokens":100}]}"#)
        #expect(OpsCharts.facts(undated).isEmpty && OpsCharts.saved(undated).isEmpty)
        let used = OpsCharts.tokensPerDay(undated)
        #expect(used.names == ["Stages", "Overhead"] && used.rows.map(\.value) == [900, 100])
        #expect(OpsCharts.tokensPerDay(nil).rows.isEmpty && OpsCharts.tokensPerDay(nil).names.isEmpty)
    }

    private func repo(_ name: String, activity: String? = nil, pending: Bool = false, failure: Bool = false) throws -> RepoHealth {
        let image = #"{"inUse":"x"\#(pending ? #","pendingBase":"node:22""# : "")\#(failure ? #","lastFailure":"boom""# : "")}"#
        return try read(#"{"repo":"/w/\#(name)","image":\#(image),"graph":{"on":false}\#(activity.map { ",\"activity\":" + $0 } ?? "")}"#)
    }

    @Test func reposAreOrderedByWhatNeedsYouAndFiltered() throws {
        let rows = [try repo("zeta"), try repo("beta", pending: true), try repo("alpha", failure: true),
                    try repo("idle", activity: #"{"status":"idle","queued":0,"recent":[],"week":{"runs":0}}"#),
                    try repo("api", activity: #"{"status":"ready","queued":1,"recent":["passed"],"week":{"runs":3,"costUsd":2}}"#)]
        #expect(RepoBoard.ordered(rows).map(\.repo.label) == ["beta", "alpha", "api", "zeta", "idle"])
        #expect(RepoBoard.ordered(rows, filter: .failing).map(\.repo.label) == ["alpha"])
        #expect(RepoBoard.ordered(rows, filter: .ready).map(\.repo.label) == ["api", "zeta"])
        let counts = RepoBoard.counts(rows)
        #expect(counts[.all] == 5 && counts[.needsYou] == 1 && counts[.idle] == 1)
        #expect(RepoBoard.summary(rows) == "1 waiting on you · 1 failing")
        #expect(RepoBoard.summary([try repo("only")]) == "1 repository")
    }

    @Test func theMachinesWordWinsOverWhatTheImageSays() throws {
        let r = try repo("x", activity: #"{"status":"idle","queued":0,"recent":[],"week":{"runs":0}}"#, pending: true)
        #expect(RepoBoard.status(r) == .idle)
        #expect(RepoBoard.status(try repo("y", pending: true)) == .needsYou)
    }

    private func draft(_ id: String, kind: String = "change_evidence", status: String, error: String? = nil) throws -> ComplianceDraft {
        try read(#"{"id":"\#(id)","kind":"\#(kind)","repo":"/w/a","title":"t","summary":"s","text":"x","status":"\#(status)","hash":"h","targets":[],"history":[],"updatedAt":"x"\#(error.map { ",\"error\":\"\($0)\"" } ?? "")}"#)
    }

    @Test func draftsFallInOneStageEach() throws {
        let drafts = [try draft("1", status: "waiting"), try draft("2", status: "edited"), try draft("3", status: "posting"), try draft("4", status: "posted"),
                      try draft("5", status: "failed", error: "boom"), try draft("6", status: "ignored"), try draft("7", kind: "release_notes", status: "waiting")]
        let c = ComplianceBoard.counts(drafts)
        #expect(c[.waiting] == 3 && c[.posting] == 1 && c[.posted] == 1 && c[.failed] == 1 && c[.ignored] == 1 && c[.all] == 7)
        #expect(ComplianceBoard.summary(drafts) == "3 waiting on you · 1 failed" && ComplianceBoard.summary([]) == "0 drafts")
        #expect(ComplianceBoard.stage(try draft("8", status: "waiting", error: "again")) == .waiting)
    }

    @Test func kindsListWhatWaitsFirst() throws {
        let drafts = [try draft("1", kind: "status_report", status: "posted"), try draft("2", kind: "status_report", status: "posted"),
                      try draft("3", kind: "release_notes", status: "waiting"), try draft("4", kind: "change_evidence", status: "waiting"), try draft("5", kind: "change_evidence", status: "posted")]
        let kinds = ComplianceBoard.kinds(drafts)
        #expect(kinds.map(\.label) == ["Change evidence", "Release notes", "Status report"])
        #expect(kinds[0] == .init(label: "Change evidence", total: 2, waiting: 1))
        #expect(ComplianceFilter.waiting.matches(drafts[2]) && !ComplianceFilter.waiting.matches(drafts[0]) && ComplianceFilter.all.matches(drafts[0]))
    }
}
#endif
