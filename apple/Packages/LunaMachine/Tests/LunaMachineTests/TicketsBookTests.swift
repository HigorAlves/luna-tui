import Foundation
import Testing
@testable import LunaMachine

/// The machine's tickets as Luna holds them, and the planner's entities: any order, the seq says.
struct TicketsBookTests {
    private func updated(_ changes: [String: WireValue], seq: Int) -> StreamMessage {
        let event = ServerSentEvent(event: "task.updated", data: Self.json(["type": "task.updated", "seq": .int(seq), "task": TicketFixture.wire(changes)]))
        return StreamMessage.read(event)
    }

    private static func json(_ value: WireValue) -> String { String(decoding: try! JSONEncoder().encode(value), as: UTF8.self) }

    private func ticket(_ changes: [String: WireValue] = [:]) -> MachineTicket { TicketFixture.ticket(changes) }

    @Test func theStreamsTaskCarriesTheWholeTicket() {
        guard case .taskUpdated(let task) = updated(["title": "New"], seq: 5000) else { Issue.record("not a task"); return }
        #expect(task.ticket?.title == "New" && task.ticket?.plan.estimateMinutes == 45)
        #expect(task.ticket?.seq == 5000, "the message's number is the ticket's")
    }

    @Test func anOlderWordIsOldNewsAndADeleteStays() {
        var book = MirrorBook<MachineTicket>()
        book.heard(updated(["title": "B"], seq: 20))
        book.heard(updated(["title": "A"], seq: 10))
        #expect(book.visible[TicketFixture.id]?.title == "B")
        book.heard(.taskDeleted(TicketFixture.id, seq: 21))
        book.heard(updated(["title": "C"], seq: 20))
        #expect(book.visible.isEmpty)
    }

    @Test func aListReplacesWhatWasHeldButNotWhatCameSince() {
        var book = MirrorBook<MachineTicket>()
        book.heard(updated(["id": "gone"], seq: 3))
        let asked = book.mark
        book.heard(updated(["title": "Since"], seq: 9))
        book.adopt([ticket(["title": "Listed", "seq": 8]), ticket(["id": "other", "seq": 8])], askedAt: asked)
        #expect(book.visible.keys.sorted() == [TicketFixture.id, "other"].sorted())
        #expect(book.visible[TicketFixture.id]?.title == "Since")
    }

    @Test func aTicketWithNoSeqIsTakenAsItComes() {
        var book = MirrorBook<MachineTicket>()
        book.adopt([ticket(["seq": nil])], askedAt: book.mark)
        #expect(book.visible.count == 1)
    }

    @Test func commentsAndSubtasksAreTheTicketsOwnInOrder() {
        var book = TicketNotes()
        func entity(_ kind: StreamEntity.Kind, _ id: String, _ seq: Int, _ value: WireValue) -> StreamMessage { .entityUpdated(StreamEntity(kind: kind, id: id, seq: seq, value: value)) }
        book.heard(entity(.subtask, "s2", 2, ["id": "s2", "taskId": "t", "text": "Second", "done": false, "order": 2]))
        book.heard(entity(.subtask, "s1", 3, ["id": "s1", "taskId": "t", "text": "First", "done": true, "order": 1]))
        book.heard(entity(.subtask, "s3", 4, ["id": "s3", "taskId": "other", "text": "Theirs", "done": false, "order": 1]))
        book.heard(entity(.comment, "c1", 5, ["id": "c1", "taskId": "t", "author": "person", "name": nil, "body": "Hi", "kind": "note", "at": "2026-12-01T10:00:00Z"]))
        #expect(book.subtasks(of: "t").map(\.text) == ["First", "Second"])
        #expect(book.comments(of: "t").map(\.body) == ["Hi"])
        book.heard(.entityDeleted(.subtask, id: "s1", seq: 6))
        #expect(book.subtasks(of: "t").map(\.text) == ["Second"])
        #expect(book.subtasks(of: "other").count == 1)
        book.heard(.taskDeleted("other", seq: 7))
        #expect(book.subtasks(of: "other").isEmpty, "a ticket gone took its own with it")
    }

    @Test func oneThatCantBeReadIsSkipped() {
        var book = TicketNotes()
        book.heard(.entityUpdated(StreamEntity(kind: .comment, id: "c", seq: 1, value: ["id": "c"])))
        book.heard(.ping)
        #expect(book.comments(of: "t").isEmpty)
    }
}

struct PlannerBookTests {
    private func heard(_ book: inout PlannerBook, _ kind: StreamEntity.Kind, _ id: String, _ seq: Int, _ value: WireValue) {
        book.heard(.entityUpdated(StreamEntity(kind: kind, id: id, seq: seq, value: value)))
    }

    @Test func eachEntityIsHeldByItsKind() {
        var book = PlannerBook()
        heard(&book, .project, "p1", 1, ["id": "p1", "name": "Luna", "prefix": "LUNA", "hue": 2, "archived": false])
        heard(&book, .label, "l1", 2, ["id": "l1", "name": "agents", "hue": 0])
        heard(&book, .template, "t1", 3, ["id": "t1", "title": "Release", "subtasks": ["Tag"], "labels": ["l1"]])
        heard(&book, .recurrence, "r1", 4, ["id": "r1", "rule": ["kind": "weekly", "days": [2, 4]], "startDay": "2026-12-01", "templateId": "t1"])
        heard(&book, .view, "v1", 5, ["id": "v1", "name": "Mine", "filter": ["query": ""], "options": [:]])
        heard(&book, .day, "2026-12-01", 6, ["id": "2026-12-01", "plannedAt": "2026-12-01T09:00:00Z", "shutDownAt": nil])
        heard(&book, .recipe, "c1", 7, ["id": "c1", "name": "Flow", "start": "{{task.brief}}"])
        #expect(book.projects.visible["p1"]?.prefix == "LUNA" && book.labels.visible["l1"]?.name == "agents")
        #expect(book.templates.visible["t1"]?.subtasks == ["Tag"] && book.recurrences.visible["r1"]?.rule?.days == [2, 4])
        #expect(book.views.visible["v1"]?.name == "Mine" && book.days.visible["2026-12-01"]?.plannedAt != nil && book.recipes.visible["c1"]?.name == "Flow")
        book.heard(.entityDeleted(.label, id: "l1", seq: 8))
        heard(&book, .label, "l1", 2, ["id": "l1", "name": "late"])
        #expect(book.labels.visible.isEmpty, "what is older than the delete doesn't bring it back")
    }

    @Test func theFocusLogAddsUpByTicketAndDay() {
        var book = PlannerBook()
        heard(&book, .focus, "f1", 1, ["id": "f1", "taskId": "t", "day": "2026-12-01", "seconds": 600, "at": "x"])
        heard(&book, .focus, "f2", 2, ["id": "f2", "taskId": "t", "day": "2026-12-01", "seconds": 300, "at": "x"])
        heard(&book, .focus, "f2", 2, ["id": "f2", "taskId": "t", "day": "2026-12-01", "seconds": 300, "at": "x"])
        heard(&book, .focus, "f3", 3, ["id": "f3", "taskId": "t", "day": "2026-12-02", "seconds": 60, "at": "x"])
        #expect(book.focusLog(of: "t") == ["2026-12-01": 900, "2026-12-02": 60], "one heard twice counts once")
        #expect(book.focusLog(of: "other").isEmpty)
    }

    @Test func aColumnsManualOrderIsHeldAndOnlyItsChangedPartGoesOut() throws {
        var book = PlannerBook()
        let a = "0f8c1d1e-0000-4000-8000-000000000001", b = "0f8c1d1e-0000-4000-8000-000000000002"
        heard(&book, .boardOrder, "o1", 1, ["id": "o1", "projectId": nil, "column": "Intake", "ids": [.string(a), .string(b)]])
        let order = try #require(book.boardOrders.visible["o1"])
        #expect(order.column == "Intake" && order.projectId == nil && order.ids == [a, b])
        #expect(order.fields.changes(to: ["projectId": .null, "column": "Intake", "ids": [.string(b), .string(a)]]) == ["ids": [.string(b), .string(a)]])
        #expect(PlannerBook.optionalKinds.contains(.boardOrder), "a machine that doesn't have it keeps no order, and is no failed read")
        try book.adopt(.boardOrder, items: [], askedAt: book.mark(of: .boardOrder))
        #expect(book.keepsBoardOrder && book.boardOrders.visible.isEmpty)
    }

    @Test func aListIsAdoptedForItsKindAlone() throws {
        var book = PlannerBook()
        heard(&book, .label, "l1", 1, ["id": "l1", "name": "agents"])
        heard(&book, .project, "p1", 1, ["id": "p1", "name": "Luna"])
        let asked = book.mark(of: .label)
        try book.adopt(.label, items: [["id": "l2", "seq": 4, "name": "deep"], ["bad": true]], askedAt: asked)
        #expect(book.labels.visible.keys.sorted() == ["l2"] && book.projects.visible.count == 1)
    }

    @Test func aChangeOfAnEntityIsOnlyThePartThatChanged() {
        let project: PlannerProject = try! (["id": "p1", "seq": 3, "name": "Luna", "prefix": "LUNA", "hue": 2, "repo": nil, "recipeId": nil, "archived": false] as WireValue).decoded()
        #expect(project.fields.changes(to: ["name": "Luna 2", "prefix": "LUNA", "hue": 2, "archived": false]) == ["name": "Luna 2"])
        #expect(project.fields.changes(to: ["hue": 2]).isEmpty)
    }
}
