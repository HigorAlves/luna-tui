import Foundation
import Testing
@testable import LunaMachine

/// The tickets' requests as they go out: their routes, what they require, and nothing they don't say.
struct TicketCallsTests {
    private static let ticketJSON = String(decoding: try! JSONEncoder().encode(TicketFixture.wire()), as: UTF8.self)
    private let id = TicketFixture.id

    private func wire(_ status: Int = 200) -> Wire { Wire(status, Self.ticketJSON) }
    private func line(_ wire: Wire) -> String { "\(wire.last?.httpMethod ?? "") \(wire.last?.url?.path ?? "")" }

    @Test func aNewTicketNamesItselfAndItsKey() async throws {
        let wire = wire(201)
        var draft = TicketDraft(id: "0f8c", title: "T", projectId: "p")
        draft.labels = ["l1"]
        _ = try await wire.client.create(draft, key: "k1")
        #expect(line(wire) == "POST /tasks" && wire.last?.value(forHTTPHeaderField: "Idempotency-Key") == "k1")
        #expect(wire.lastBody?["id"] == "0f8c" && wire.lastBody?["source"] == ["kind": "luna", "by": "person"] && wire.lastBody?["labels"] == ["l1"])
        #expect(wire.lastBody?["description"] == nil, "what isn't set isn't sent")
    }

    @Test func aTicketMadeFromAChatMessageSaysWhatItStandsFor() async throws {
        let wire = wire(201)
        _ = try await wire.client.create(TicketDraft(id: "0f8c", title: "T", standsFor: "teams:19:abc"), key: "k2")
        #expect(wire.lastBody?["source"] == ["kind": "notch", "ref": "teams:19:abc", "id": "0f8c"])
    }

    @Test func anEditGoesToItsRouteOnItsSeq() async throws {
        let edit = try TicketEdit(["title": "T", "day": nil])
        let wire = wire()
        _ = try await wire.client.edit(id, edit.part(.text), of: .text, seq: 7)
        #expect(line(wire) == "PATCH /tasks/\(id)" && wire.last?.value(forHTTPHeaderField: "If-Match") == "7" && wire.lastBody == ["title": "T"])
        _ = try await wire.client.edit(id, edit.part(.plan), of: .plan, seq: 8)
        #expect(line(wire) == "PATCH /tasks/\(id)/plan-fields" && wire.lastBody == ["day": nil], "null clears")
    }

    /// A session's edit says so where each route takes it; a person's says nothing.
    @Test func aSessionsEditSaysItIs() async throws {
        let edit = try TicketEdit(["title": "T", "day": nil]), wire = wire()
        _ = try await wire.client.edit(id, edit.part(.text), of: .text, seq: 7, session: "s1")
        #expect(wire.lastBody == ["title": "T", "editedBy": ["kind": "session", "sessionId": "s1"]] && wire.last?.value(forHTTPHeaderField: "X-Luna-By") == nil)
        _ = try await wire.client.edit(id, edit.part(.plan), of: .plan, seq: 8, session: "s1")
        #expect(wire.lastBody == ["day": nil] && wire.last?.value(forHTTPHeaderField: "X-Luna-By") == "session")
        let step = Wire(200, #"{"id":"st","taskId":"t","text":"x","done":true,"order":0,"seq":9}"#)
        _ = try await step.client.editSubtask(ticket: id, "st", ["done": true], seq: 3, session: "s1")
        #expect(step.last?.value(forHTTPHeaderField: "X-Luna-By") == "session" && step.last?.value(forHTTPHeaderField: "If-Match") == "3")
        _ = try await step.client.editSubtask(ticket: id, "st", ["done": true], seq: 3)
        #expect(step.last?.value(forHTTPHeaderField: "X-Luna-By") == nil)
        #expect(TicketFixture.ticket(["editedBySession": ["criteria", "title"]]).editedBySession == ["criteria", "title"] && TicketFixture.ticket().editedBySession.isEmpty)
    }

    /// A report's pull request goes with the branch it is on.
    @Test func aReportCarriesItsBranch() throws {
        var report = TicketReport(sessionId: "s", reportKey: "k")
        report.branch = "luna/x"
        #expect(try WireValue(encoding: report)["branch"] == "luna/x")
        let session: TicketSession = try WireValue.object(["sessionId": "s", "agent": "codex", "branch": "luna/x"]).decoded()
        #expect(session.branch == "luna/x")
    }

    @Test func aMoveCarriesWhatItDecides() async throws {
        let wire = wire()
        let drop = try TicketDrop.of(TicketFixture.ticket(), on: .triage).get()
        _ = try await wire.client.move(id, drop)
        #expect(line(wire) == "POST /tasks/\(id)/move" && wire.last?.value(forHTTPHeaderField: "If-Match") == "4182" && wire.lastBody == ["to": "Triage"])
    }

    @Test func aDecisionAlwaysNamesItsGate() async throws {
        let wire = wire()
        _ = try await wire.client.decide(ticket: id, TicketGateDecision(.approved, gate: "g1", untestable: ["C2"]))
        #expect(line(wire) == "POST /tasks/\(id)/decision" && wire.lastBody == ["decision": "approved", "gate": "g1", "untestable": ["C2"]])
        _ = try await wire.client.decide(ticket: id, TicketGateDecision(.sentBack, gate: "g1", reason: "Too big"))
        #expect(wire.lastBody == ["decision": "sent_back", "gate": "g1", "reason": "Too big"])
    }

    @Test func theTicketsActsGoWhereTheyAreNamed() async throws {
        let wire = wire()
        let c = wire.client
        func went(_ path: String, _ body: WireValue? = nil, _ act: () async throws -> MachineTicket) async throws {
            _ = try await act()
            #expect(line(wire) == path)
            if let body { #expect(wire.lastBody == body, "\(path)") }
        }
        try await went("POST /tasks/\(id)/start", [:]) { try await c.start(ticket: id) }
        try await went("POST /tasks/\(id)/answers", ["answers": ["Q?": "A"]]) { try await c.answer(ticket: id, ["Q?": "A"]) }
        try await went("POST /tasks/\(id)/gate/hold", ["hold": true]) { try await c.hold(ticket: id, true) }
        try await went("POST /tasks/\(id)/archive", ["reason": "duplicate"]) { try await c.archive(ticket: id, reason: "duplicate") }
        try await went("POST /tasks/\(id)/questions/post") { try await c.postQuestions(ticket: id) }
        try await went("POST /tasks/\(id)/escalation-reason", ["reason": "plan_wrong"]) { try await c.correctEscalation(ticket: id, reason: "plan_wrong") }
        try await went("PATCH /tasks/\(id)/record", ["size": "S"]) { try await c.editRecord(ticket: id, [.size: "S"]) }
        try await went("PATCH /tasks/\(id)/stages", ["stages": ["triage": nil]]) { try await c.setEngine(ticket: id, pack: "triage", nil) }
        try await went("POST /tasks/\(id)/dedup", ["choice": "duplicate", "of": ["x"]]) { try await c.answerDedup(ticket: id, .duplicate(of: "x")) }
        try await went("POST /tasks/\(id)/dedup", ["choice": "neither"]) { try await c.answerDedup(ticket: id, .neither) }
        try await went("POST /tasks/\(id)/merge", ["into": "x"]) { try await c.merge(ticket: id, into: "x") }
        try await went("POST /tasks/\(id)/findings/f1/dismiss", ["reason": "no"]) { try await c.dismissFinding(ticket: id, "f1", reason: "no") }
        try await went("POST /tasks/\(id)/design/findings/f1/waive", ["kind": "accepted", "reason": "brand"]) { try await c.waiveDesignFinding(ticket: id, "f1", TicketWaiver(.accepted, reason: "brand")) }
        try await went("POST /tasks/\(id)/findings", ["title": "t", "severity": "should_fix"]) { try await c.addFinding(ticket: id, TicketNewFinding(title: "t", severity: .shouldFix), key: "k") }
        try await went("POST /tasks/\(id)/evidence/feedback", ["useful": true]) { try await c.rateEvidence(ticket: id, useful: true) }
        try await went("POST /tasks/\(id)/session") { try await c.take(ticket: id, TicketTake(sessionId: "s", agent: .codex)) }
        try await went("POST /tasks/\(id)/handoff", ["force": true, "note": "n"]) { try await c.handOff(ticket: id, TicketHandoff(by: .force, note: "n")) }
        try await went("POST /tasks/\(id)/worktree/remove") { try await c.removeWorktree(ticket: id) }
        #expect(wire.last?.url?.query == nil)
        _ = try await c.removeWorktree(ticket: id, discard: true)
        #expect(wire.last?.url?.query == "discard=true")
    }

    @Test func commentsAndSubtasksCarryTheirOwnKey() async throws {
        let wire = Wire(201, #"{"id":"c1","taskId":"t","author":"person","name":null,"body":"Hi","kind":"note","at":"a","seq":4}"#)
        _ = try await wire.client.comment(ticket: id, commentId: "c1", body: "Hi")
        #expect(line(wire) == "POST /tasks/\(id)/comments" && wire.last?.value(forHTTPHeaderField: "Idempotency-Key") == "comment:c1")
        #expect(wire.lastBody == ["id": "c1", "body": "Hi", "kind": "note", "author": "person"])
    }

    @Test func aPlannerEntityIsMadeEditedAndRemoved() async throws {
        let wire = Wire(200, #"{"id":"l1","seq":3,"name":"agents","hue":0,"excludedFromCapacity":false}"#)
        let made: PlannerLabel = try await wire.client.create(id: "l1", ["name": "agents"])
        #expect(line(wire) == "POST /planner/label" && wire.last?.value(forHTTPHeaderField: "Idempotency-Key") == "label:l1" && wire.lastBody == ["id": "l1", "name": "agents"])
        #expect(made.name == "agents")
        let _: PlannerLabel = try await wire.client.edit(id: "l1", ["hue": 2], seq: 3)
        #expect(line(wire) == "PATCH /planner/label/l1" && wire.last?.value(forHTTPHeaderField: "If-Match") == "3")
        try await wire.client.delete(PlannerLabel.self, id: "l1")
        #expect(line(wire) == "DELETE /planner/label/l1")
        try await wire.client.log(focus: ["id": "f", "taskId": nil], key: "f")
        #expect(line(wire) == "POST /planner/focus" && wire.lastBody?["taskId"] == .null && wire.last?.value(forHTTPHeaderField: "Idempotency-Key") == "f")
    }

    /// A refusal's item is the ticket as it is now.
    @Test func aStaleEditSaysTheTicketAsItIs() async throws {
        let wire = Wire(409, #"{"error":"stale_seq","message":"title changed","current":\#(Self.ticketJSON)}"#)
        do {
            _ = try await wire.client.edit(id, ["title": "T"], of: .text, seq: 1)
            Issue.record("not refused")
        } catch let error as MachineError {
            #expect(error.current(as: MachineTicket.self)?.title == "Resume sessions")
        }
    }

    @Test func aDetailReadsWhatItCan() throws {
        let detail: TicketDetail = try ([
            "task": TicketFixture.wire(), "stageRuns": [["id": "r1", "stage": "triage", "attempt": 1, "status": "passed", "outcome": "pass", "costUsd": 0.5],
                                                       ["id": "r2", "stage": "implementing", "attempt": 2, "status": "running", "costUsd": nil], ["bad": 1]],
            "approvals": [["id": "a1", "kind": "awaiting_approval", "requested": ["brief": "b"], "decision": "approved"], ["id": "a2", "kind": "awaiting_ship", "requested": [:], "decision": nil]],
            "events": [["id": "1", "taskId": "t", "kind": "stage.started", "payload": [:], "at": "x"]],
            "artifacts": [["id": "f", "stageRunId": "r1", "kind": "screenshot", "label": "After", "path": "/secret", "name": "a.png", "href": "/tasks/t/artifacts/f"]],
            "buildProgress": ["scenarios": [["id": "S1", "state": "green"], ["id": "S2", "state": "red"]], "budget": ["iterations": 3, "tokens": nil, "minutes": 2, "limits": ["max_iterations": 9]]],
            "reports": ["build": nil, "verify": ["findings": [["title": "Leak", "path": "a.swift", "line": 3, "severity": "blocker", "confidence": 1]]]],
            "ship": ["pr": ["number": 12, "url": "u"], "ready": false, "checklist": [["id": "ci", "ok": true, "detail": "green"]]],
        ] as WireValue).decoded()
        #expect(detail.runs.count == 2 && detail.running?.id == "r2" && detail.spentUsd == 0.5)
        #expect(detail.open?.id == "a2" && detail.latest("awaiting_approval")?.requested["brief"] == "b")
        #expect(detail.progress?.green == 1 && detail.progress?.budget?.limits?.max_iterations == 9)
        #expect(detail.reports?.verify?.findings.first?.severity == "blocker" && detail.ship?.checklist.first?.ok == true && detail.artifacts.first?.isImage == true)
    }
}
