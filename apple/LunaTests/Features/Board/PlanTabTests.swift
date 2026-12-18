import Foundation
import LunaMachine
import Testing
@testable import Luna

/// The Plan and Tests tabs' words, and the page's tab rule, after a plan was approved.
@MainActor
struct PlanTabTests {
    @Test func aStepSaysItsSizeAndWhatItWaitsFor() {
        #expect(TicketPlanWords.stepMeta(lines: 40, needs: []) == "~40 lines")
        #expect(TicketPlanWords.stepMeta(lines: 25, needs: [1]) == "~25 lines · needs step 1")
        #expect(TicketPlanWords.stepMeta(lines: nil, needs: [1, 2]) == "needs steps 1, 2")
        #expect(TicketPlanWords.stepMeta(lines: nil, needs: []) == nil)
    }

    @Test func theGroupsAreCountedInWords() {
        #expect(TicketPlanWords.groups(count: 1, largest: 2) == "1 independent group, largest 2")
        #expect(TicketPlanWords.groups(count: 3, largest: 4) == "3 independent groups, largest 4")
    }

    @Test func theTriageRecordSaysWhoDecidedAndHowPressingItIs() throws {
        func record(_ json: String) throws -> TicketCard.Record { try JSONDecoder().decode(TicketCard.Record.self, from: Data(json.utf8)) }
        let person = try record(#"{"kind":"feature","size":"m","version":2,"decisionBy":"person","editedFields":["size","type"],"urgencyDetail":{"priority":"P2","subScores":{"who":2,"what":2,"impact":1,"time":1,"demand":3}}}"#)
        #expect(TicketPlanWords.triageHead(person) == "Triage record v2 · corrected by a person (size, type)")
        #expect(TicketPlanWords.priority(person) == "P2 · who 2, what 2, impact 1, time 1, demand 3")
        let machine = try record(#"{"kind":"bug","size":"s","urgencyDetail":{"priority":"P0"}}"#)
        #expect(TicketPlanWords.triageHead(machine) == "Triage record v1 · decided by the machine" && TicketPlanWords.priority(machine) == "P0")
        #expect(TicketPlanWords.priority(try record(#"{"kind":"bug","size":"s"}"#)) == nil)
    }

    @Test func aTimeIsAClockWhateverTheLocale() {
        #expect(TicketPlanWords.when("2026-10-22T09:55:00Z", in: .gmt) == "22 Oct 09:55")
        #expect(TicketPlanWords.when(nil, in: .gmt) == nil && TicketPlanWords.when("nonsense", in: .gmt) == nil)
    }

    @Test func aStaleMapSaysHowFarBehind() {
        #expect(TicketPlanWords.stale(7) == "Stale: the graph is 7 commits behind the default branch; treat the map as a lead")
        #expect(TicketPlanWords.stale(0) == "Stale: the graph is many commits behind the default branch; treat the map as a lead")
    }

    @Test func aCheckSaysItsVerdictInWords() {
        #expect(["proceed", "flag", "ask", "skipped"].map(TicketPlanWords.verdict) == ["Clear", "Flagged", "Unsure", "Skipped"])
    }

    /// The risk meter: the level in words and where its mark sits on the green-to-red bar.
    @Test func theRiskMeterMarksTheLevel() {
        let low = TicketPlanWords.risk("low"), medium = TicketPlanWords.risk("medium"), high = TicketPlanWords.risk("high")
        #expect([low.words, medium.words, high.words] == ["Low", "Medium", "High"])
        #expect(TicketPlanWords.risk("HIGH") == high, "the level's case does not matter")
        #expect(TicketPlanWords.risk("unheard of") == medium, "an unknown level reads as Medium")
        #expect(0 < low.mark && low.mark < medium.mark && medium.mark < high.mark && high.mark < 1, "the mark rises along the bar")
    }
}
