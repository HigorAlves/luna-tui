import Foundation
import Testing
@testable import LunaMachine

@Suite struct OpsSeriesTests {
    private func day(_ d: String, closed: Int = 0, cost: Double = 0) -> String {
        #"{"day":"\#(d)","closed":\#(closed),"waitingOnYou":0,"escalated":0,"firstPassRate":null,"costUsd":\#(cost),"byRepo":[{"repo":"/w/shop","closed":\#(closed),"costUsd":\#(cost)}],"byEngine":[{"engine":"claude:opus","stageRuns":2,"costUsd":\#(cost)}]}"#
    }

    @Test func aDayReadsWithItsParts() throws {
        let s: OpsSeries = try opsRead(#"{"days":[\#(day("2026-12-14", closed: 3, cost: 1.5))],"hours":[{"weekday":0,"hour":9,"runs":4}]}"#)
        #expect(s.days.count == 1 && s.days[0].closed == 3 && s.days[0].byRepo[0].repo?.label == "shop" && s.days[0].byEngine[0].stageRuns == 2)
        #expect(s.hours.first?.runs == 4 && s.hours.first?.hour == 9)
        #expect(s.days[0].date != nil)
    }

    @Test func aMachineThatSendsLessStillReads() throws {
        let s: OpsSeries = try opsRead(#"{"days":[{"day":"2026-12-14"},{"nope":1}]}"#)
        #expect(s.days.map(\.day) == ["2026-12-14"] && s.days[0].closed == 0 && s.hours.isEmpty)
    }

    @Test func theChangeComparesWithTheRangeBefore() throws {
        let days = (1...4).map { day("2026-12-0\($0)", closed: $0 <= 2 ? 2 : 3) }.joined(separator: ",")
        let s: OpsSeries = try opsRead(#"{"days":[\#(days)]}"#)
        let c = s.compare(range: 2)
        #expect(c.closed == 6 && c.previous.count == 2)
        #expect(c.change { Double($0.closed) } == 50)
        #expect(c.values { Double($0.closed) } == [3, 3])
    }

    @Test func noPeriodBeforeIsNoChange() throws {
        let s: OpsSeries = try opsRead(#"{"days":[\#(day("2026-12-01", closed: 2))]}"#)
        #expect(s.compare(range: 7).change { Double($0.closed) } == nil)
        #expect(!s.compare(range: 7).isEmpty)
        #expect(OpsSeries(days: []).compare(range: 7).isEmpty)
    }

    @Test func aRepositoryCarriesItsActivityOrNone() throws {
        let with: [RepoHealth] = try opsRead(#"[{"repo":"/w/a","image":{"inUse":"x"},"graph":{"on":false},"activity":{"status":"needs_you","queued":2,"recent":["passed","failed","weird"],"week":{"runs":5,"firstPassRate":0.8,"escalationRate":null,"costUsd":3.2}}},{"repo":"/w/b","image":{"inUse":"x"},"graph":{"on":false}}]"#)
        #expect(with[0].activity?.status == .needsYou && with[0].activity?.queued == 2 && with[0].activity?.week.runs == 5)
        #expect(with[0].activity?.recent == [.passed, .failed, .unknown])
        #expect(with[1].activity == nil)
    }

    @Test func recentRunsAndTheEconomyRead() throws {
        let r: OpsRecentRuns = try opsRead(#"{"runs":[{"id":"r1","repo":"/w/a","stage":"build","outcome":"needs_you","durationMs":1200,"costUsd":0.2},{"id":"r2","stage":"x","outcome":"nope"}]}"#)
        #expect(r.runs.map(\.outcome) == [.needsYou, .unknown])
        let e: OpsEconomySeries = try opsRead(#"{"days":[{"day":"2026-12-01","tokensSaved":null,"confirmed":2,"contradicted":1}]}"#)
        #expect(!e.hasTokens && e.days[0].confirmed == 2)
        let none: OpsEconomySeries = try opsRead(#"{"days":[{"day":"2026-12-01","tokensSaved":null,"confirmed":null,"contradicted":null,"execTokens":5,"overheadTokens":1}]}"#)
        #expect(none.days[0].confirmed == nil && none.days[0].execTokens == 5)
    }
}
