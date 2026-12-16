import Foundation
import Testing
@testable import LunaMachine

/// A person's edit of a ticket: which route takes a field, what is refused, what it shows on its way.
struct TicketEditTests {
    @Test func eachFieldGoesToTheRouteThatTakesIt() throws {
        let edit = try TicketEdit(["title": "T", "repo": "github.com/acme/app", "labels": ["l1"], "startMinute": 540, "day": nil])
        #expect(edit.part(.text) == ["title": "T", "repo": "github.com/acme/app"])
        #expect(edit.part(.plan) == ["labels": ["l1"], "startMinute": 540, "day": nil], "null clears a plan field")
        #expect(edit.changes.count == 5)
    }

    @Test(arguments: ["state", "number", "hold", "dependsOn", "session", "execution", "gate", "moves", "actualSeconds", "wat"])
    func whatIsntAPersonsIsNeverSent(_ field: String) {
        #expect(throws: TicketPatch.Refused.self) { try TicketEdit(["title": "T", field: 1]) }
    }

    @Test(arguments: [("labels", WireValue.string("l1")), ("estimateMinutes", -5), ("estimateMinutes", "45"), ("manualPriority", "unknown"),
                      ("manualPriority", "P0"), ("day", 3), ("order", "first"), ("title", 3)])
    func aWrongShapeIsRefused(_ field: String, _ value: WireValue) {
        #expect(throws: TicketPatch.Refused.self) { try TicketEdit([field: value]) }
    }

    @Test func anEditShowsOnTheTicketBeforeItIsAnswered() throws {
        var ticket = TicketFixture.ticket()
        let edit = try TicketEdit(["title": "Renamed", "criteria": ["A", "B"], "labels": ["l1", "l2"], "manualPriority": "urgent", "estimateMinutes": nil,
                                   "startMinute": 600, "dayOrder": 2.5, "day": "2026-12-02", "repo": nil, "dueAt": "2026-12-04T23:59:59Z"])
        ticket.set(edit.changes)
        #expect(ticket.title == "Renamed" && ticket.criteria == ["A", "B"] && ticket.repo == nil)
        #expect(ticket.plan.labels == ["l1", "l2"] && ticket.plan.manualPriority == .urgent && ticket.plan.estimateMinutes == nil)
        #expect(ticket.plan.startMinute == 600 && ticket.plan.dayOrder == 2.5 && ticket.plan.day == "2026-12-02" && ticket.plan.dueAt != nil)
        #expect(edit.less(ticket).isEmpty, "what reads so already is no change")
    }

    @Test func onlyWhatChangedIsLeftOfAnEdit() throws {
        let ticket = TicketFixture.ticket()
        let edit = try TicketEdit(["title": .string(ticket.title), "estimateMinutes": 45, "order": 2, "dayOrder": 3, "manualPriority": "high"])
        #expect(edit.less(ticket).changes == ["dayOrder": 3])
    }

    @Test func everyPersonsFieldCanBeSetAndReadBack() throws {
        let values: [String: WireValue] = ["title": "x", "description": "x", "criteria": ["x"], "repo": "github.com/a/b", "projectId": "p", "labels": ["l"], "dueAt": "d",
                                           "manualPriority": "low", "estimateMinutes": 1, "day": "2026-01-01", "dayOrder": 1.5, "startMinute": 2, "order": 3.5,
                                           "recurrenceId": "r", "eventRef": "e", "recipeId": "c"]
        #expect(Set(values.keys) == Set(TicketPatch.Field.allCases.map(\.rawValue)).subtracting(["repoPath"]).union(TicketPlan.Field.allCases.map(\.rawValue)))
        var ticket = TicketFixture.ticket()
        ticket.set(values)
        for (field, value) in values { #expect(ticket.personValue(field) == value, "\(field)") }
    }
}

struct TicketCardTests {
    @Test func theCardIsReadBesideThePlan() {
        let card = TicketFixture.ticket([
            "branch": "luna/app-14", "diff": ["added": 12, "removed": 3], "tests": ["passed": 4, "total": 5], "completedAt": nil, "worktreePath": "/secret/path",
            "gate": ["id": "g1", "state": "awaiting_approval", "requested": ["brief": "Do it"]], "stages": ["triage": "claude:haiku"],
            "record": ["kind": "bug", "size": "S", "risk": "low", "editedFields": ["size"], "qa": [], "urgencyDetail": ["priority": "P1", "subScores": [:]]],
            "jira": ["key": "PLAT-1", "url": "https://x", "blocked": ["wanted": "Done", "current": "To do", "why": "no transition", "at": "t"]],
            "sla": ["gate": ["dueAt": "d", "overdue": true, "targetSecs": 3600, "since": "s"], "stage": nil, "cycle": nil, "jiraDue": nil],
            "evidence": ["summary": "Works", "format": "captures", "scenarios": [["text": "a", "test": nil, "result": "pass"]], "media": [["kind": "screenshot", "label": "a", "url": "u"]]],
            "merged": [["id": "m1"]], "lastRoll": ["from": "a", "onto": "b"], "rolledCount": 2, "actualSeconds": 90,
        ]).card
        #expect(card.branch == "luna/app-14" && card.diff?.added == 12 && card.tests?.total == 5 && card.worktree)
        #expect(card.requested?["brief"]?.string == "Do it" && card.engines == ["triage": "claude:haiku"])
        #expect(card.record?.priority == "P1" && card.record?.editedFields == ["size"] && card.jira?.blocked?.wanted == "Done")
        #expect(card.clocks?.gate?.overdue == true && card.clocks?.stage == nil)
        #expect(card.evidence?.scenarios.first?.result == "pass" && card.evidence?.media.first?.kind == "screenshot")
        #expect(card.merged == ["m1"] && card.rolledCount == 2 && card.actualSeconds == 90 && card.lastRoll?.onto == "b")
    }

    /// One part a newer machine writes another way takes only itself.
    @Test func aPartThatCantBeReadIsMissingAndTheTicketStays() {
        let ticket = TicketFixture.ticket(["record": "later", "evidence": 3, "sla": [], "jira": ["nokey": true], "diff": "x", "stages": []])
        #expect(ticket.title == "Resume sessions")
        #expect(ticket.card.record == nil && ticket.card.evidence == nil && ticket.card.jira == nil && ticket.card.diff == nil && ticket.card.engines.isEmpty)
    }
}
