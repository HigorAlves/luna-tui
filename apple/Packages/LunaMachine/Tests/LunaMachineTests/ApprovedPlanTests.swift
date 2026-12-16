import Foundation
import Testing
@testable import LunaMachine

/// A plan after its approval: everything the gate held stays readable, as luna-tui's Plan page shows it.
struct ApprovedPlanTests {
    private static let requested: WireValue = [
        "brief": "Keep the row after a reload.", "lane": "full", "laneNote": "touches the store",
        "plan": [
            "acceptance_criteria": [["id": "C1", "text": "The row comes back"], ["id": "C2", "text": "It is quick"]],
            "steps": [
                ["description": "Store the id", "est_loc": 40, "files": ["a.swift"], "new_files": ["b.swift"], "done_when": ["id is stored", "id is read"], "needs": []],
                ["description": "Read it back", "est_loc": 25, "files": ["c.swift"], "done_when": ["row shown"], "needs": [1]],
            ],
            "out_of_scope": ["iOS"], "rollback": "Revert", "migration": "None",
        ],
        "assumptions": ["One window"],
        "groups": ["count": 1, "sizes": [2], "largest": 2],
        "cases": [
            ["id": "S1", "title": "Row is there", "criterion_ref": "C1", "type": "happy", "layer": "unit", "approach": "reload and look"],
            ["id": "S2", "title": "Row survives a crash", "criterion_ref": "C1", "type": "edge", "layer": "e2e", "approach": "kill the app"],
            ["id": "S3", "title": "Loads fast", "criterion_ref": "C2", "type": "happy", "layer": "unit", "approach": "time it"],
        ],
        "risk": ["level": "high", "scores": ["blast_radius": 3, "reversibility": 2, "data_sensitivity": 1.5]],
        "approvalRule": ["needed": 2, "text": "two people, one of them an owner"], "approvers": ["ana", "bo"],
        "council": ["passed": false, "transcript": [
            ["member": "security", "round": 1, "summary": "one gap", "findings": [["title": "Token in log"]]],
            ["member": "second", "round": 1, "summary": "fine", "findings": []],
        ]],
        "map": ["components": ["store", "ui"], "files": ["a.swift", ["path": "t.swift", "role": "test"], ["path": "r.swift", "role": "read"]],
                "entry_points": ["Store.load"], "owners": ["@core"], "confidence": "high", "stale": true, "behind": 7],
        "revisions": [["at": "2026-10-22T09:55:00Z", "before": ["brief": "x"], "after": ["brief": "y", "assumptions": []]]],
    ]

    private func gate(_ requested: WireValue, decision: WireValue = nil, reason: WireValue = nil, at: WireValue = nil) -> WireValue {
        ["id": .string("g\(UUID().uuidString.prefix(4))"), "kind": "awaiting_approval", "requested": requested, "decision": decision, "reason": reason, "decidedAt": at]
    }

    private func page(_ approvals: [WireValue], tests: WireValue? = nil, state: String = "implementing") throws -> PlanPage {
        let t: [String: WireValue] = ["state": .string(state)]
        var parts: [String: WireValue] = ["approvals": .array(approvals)]
        if let tests { parts["tests"] = tests }
        return try #require(PlanPage(TicketFixture.ticket(t), TicketSectionTests.detail(t, parts)))
    }

    private func without(_ key: String, _ set: [String: WireValue] = [:]) -> WireValue {
        guard case .object(var o) = Self.requested else { return Self.requested }
        o[key] = nil
        for (k, v) in set { o[k] = v }
        return .object(o)
    }

    @Test func anApprovedPlanKeepsEveryStepFieldAndItsGroups() throws {
        let p = try page([gate(Self.requested, decision: "approved")])
        #expect(p.steps.count == 2 && p.steps[0].newFiles == ["b.swift"] && p.steps[0].doneWhen == ["id is stored", "id is read"] && p.steps[0].needs.isEmpty)
        #expect(p.steps[1].needs == [1] && p.steps[1].lines == 25)
        #expect(p.groups == PlanPage.Groups(count: 1, largest: 2))
        #expect(p.migration == "None" && p.rollback == "Revert" && p.outOfScope == ["iOS"] && p.assumptions == ["One window"])
    }

    @Test func theCodeMapKeepsItsComponentsEntryPointsOwnersAndStaleNote() throws {
        let map = try #require(try page([gate(Self.requested, decision: "approved")]).codeMap)
        #expect(map.components == ["store", "ui"] && map.entryPoints == ["Store.load"] && map.owners == ["@core"] && map.stale == 7)
        #expect(map.files.map(\.path) == ["a.swift", "t.swift", "r.swift"] && map.files.map(\.role) == ["change", "test", "read"])
        #expect(map.byRole.map(\.role) == ["change", "read", "test"])
    }

    @Test func aPlanWithNoMapSaysWhy() throws {
        let p = try page([gate(without("map", ["mapNote": "no graph for this repo"]), decision: "approved")])
        #expect(p.codeMap == nil && p.mapNote == "no graph for this repo")
    }

    @Test func riskKeepsItsScoresLaneRuleApproversAndCouncil() throws {
        let p = try page([gate(Self.requested, decision: "approved")])
        #expect(p.riskLevel == "high" && p.riskScores.map(\.label) == ["Blast radius", "Reversibility", "Data sensitivity"] && p.riskScores.map(\.value) == ["3", "2", "1.5"])
        #expect(p.lane == "full" && p.approvers.rule == "two people, one of them an owner" && p.approvers.names == ["ana", "bo"])
        #expect(p.council == "1 finding open")
    }

    @Test func theHistoryRunsAcrossPlanVersionsWithTimesAndReasons() throws {
        let again: WireValue = ["brief": "Second", "revisions": []]
        let p = try page([gate(Self.requested, decision: "sent_back", reason: "too wide", at: "2026-10-22T10:30:00Z"),
                          gate(again, decision: "approved", at: "2026-10-22T11:00:00Z")])
        #expect(p.historyEntries.map(\.plan) == [1, 1, 2])
        #expect(p.historyEntries.map(\.text) == ["assumptions, brief edited", "sent back", "approved"])
        #expect(p.historyEntries[0].at == "2026-10-22T09:55:00Z" && p.historyEntries[1].reason == "too wide" && p.historyEntries[2].at == "2026-10-22T11:00:00Z")
        #expect(p.history == ["assumptions, brief edited", "sent back · too wide", "approved"])
    }

    @Test func theLatestPlanIsReadWhateverItsDecision() throws {
        let p = try page([gate(Self.requested, decision: "approved")])
        #expect(!p.isOpen && p.brief == "Keep the row after a reload.")
    }

    // MARK: Tests

    @Test func theTestsPageGroupsScenariosUnderTheirCriterionBeforeAnyVerdictExists() throws {
        let t: [String: WireValue] = ["state": "implementing"]
        let detail = TicketSectionTests.detail(t, ["approvals": [gate(Self.requested, decision: "approved")]])
        let tests = try #require(TestsPage(TicketFixture.ticket(t), detail))
        #expect(tests.groups.map(\.criterionId) == ["C1", "C2"] && tests.groups.map { $0.cases.count } == [2, 1])
        #expect(tests.groups[0].text == "The row comes back" && tests.total == 3 && tests.judged == 0)
        #expect(tests.cases.allSatisfy { $0.verdict == .pending } && tests.groups[0].cases[1].approach == "kill the app")
        #expect(tests.summary == "3 cases over 2 criteria")
        #expect(tests.groups[0].cases[0].tag == "S1 happy · unit")
    }

    @Test func verdictsJoinOnIdAndTheSummaryCountsVerifying() throws {
        let t: [String: WireValue] = ["state": "verifying"]
        let results: WireValue = ["cases": [["id": "S1", "title": "Row is there", "verdict": "pass"], ["id": "S2", "title": "Row survives a crash", "verdict": "fail"], ["id": "S3", "title": "Loads fast", "verdict": "pending"]],
                                  "totals": ["passed": 1, "failed": 1, "pending": 1]]
        let detail = TicketSectionTests.detail(t, ["approvals": [gate(Self.requested, decision: "approved")], "tests": results])
        let tests = try #require(TestsPage(TicketFixture.ticket(t), detail))
        #expect(tests.groups[0].cases.map(\.verdict) == [.pass, .fail] && tests.groups[1].cases.map(\.verdict) == [.pending])
        #expect(tests.summary == "3 cases over 2 criteria · verifying 1/2")
    }

    @Test func casesOfNoCriterionComeLastAndNoCasesIsNoPage() throws {
        let t: [String: WireValue] = ["state": "implementing"]
        let loose = without("cases", ["cases": [["id": "S9", "title": "Stray", "type": "edge"]]])
        let tests = try #require(TestsPage(TicketFixture.ticket(t), TicketSectionTests.detail(t, ["approvals": [gate(loose, decision: "approved")]])))
        #expect(tests.groups.map(\.criterionId) == [nil] && tests.groups[0].text == "(no criterion)" && tests.summary == "1 case over 1 criterion")
        let none = without("cases", ["cases": []])
        #expect(TestsPage(TicketFixture.ticket(t), TicketSectionTests.detail(t, ["approvals": [gate(none, decision: "approved")]])) == nil)
    }

    @Test func theTestsTabAppearsAfterApprovalWheneverThePlanHasCases() throws {
        let t: [String: WireValue] = ["state": "implementing"]
        let detail = TicketSectionTests.detail(t, ["approvals": [gate(Self.requested, decision: "approved")]])
        let rail = TicketSection.rail(TicketFixture.ticket(t), detail)
        #expect(rail.contains(.plan) && rail.contains(.tests) && !rail.contains(.review))
        let bare = TicketSectionTests.detail(t, ["approvals": [gate(without("cases", ["cases": []]), decision: "approved")]])
        #expect(!TicketSection.rail(TicketFixture.ticket(t), bare).contains(.tests))
    }

    // MARK: Triage record

    @Test func theTriageRecordKeepsItsPrioritySubScoresAndWhoDecided() throws {
        let record: WireValue = ["kind": "feature", "size": "m", "summary": "Keep it", "typeOfWork": "ui", "riskPrelim": "low", "version": 2, "decisionBy": "person",
                                 "editedFields": ["size"], "urgencyDetail": ["priority": "P2", "subScores": ["who": 2, "what": 2, "impact": 1, "time": 1, "demand": 3]]]
        let ticket = TicketFixture.ticket(["record": record])
        let r = try #require(ticket.card.record)
        #expect(r.version == 2 && r.decidedByPerson && r.editedFields == ["size"])
        #expect(r.priorityScores.map(\.label) == ["who", "what", "impact", "time", "demand"] && r.priorityScores.map(\.value) == [2, 2, 1, 1, 3])
    }
}
