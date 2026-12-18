import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The board on the machine: shown at once, sent, and answered.
@MainActor
struct MachineBackingTests {
    private let rig = MachineBoardRig()

    private func answer(_ key: String, _ status: Int = 200, _ changes: [String: WireValue] = [:]) { rig.machine.answer(key, status, TicketJSON.text(TicketJSON.wire(changes))) }

    @Test func anEditShowsAtOnceAndGoesOutOnItsSeq() async throws {
        try await rig.live()
        answer("PATCH \(rig.path)", 200, ["title": "Renamed", "seq": 110])
        rig.store.edit(TicketJSON.id) { $0.title = "Re" }
        rig.store.edit(TicketJSON.id) { $0.title = "Renamed" }
        #expect(rig.task.title == "Renamed")
        // Something else is heard meanwhile: what was typed stays on top.
        rig.says(["estimateMinutes": 60], seq: 105)
        #expect(rig.task.title == "Renamed" && rig.task.estimateMinutes == 60)
        await eventually("sent") { rig.machine.count("PATCH \(rig.path)") == 1 }
        #expect(rig.machine.last("PATCH \(rig.path)")?.headers["If-Match"] == "100" && rig.machine.last("PATCH \(rig.path)")?.json == ["title": "Renamed"])
        await eventually("answered") { rig.task.machine?.isPending == false }
        #expect(rig.task.title == "Renamed")
    }

    @Test func aFieldChangedElsewhereKeepsYourTextVisible() async throws {
        try await rig.live()
        rig.machine.answer("PATCH \(rig.path)", 409, TicketJSON.text(["error": "stale_seq", "message": "title changed", "current": TicketJSON.wire(["title": "Theirs", "seq": 120])]))
        rig.store.edit(TicketJSON.id) { $0.title = "Mine" }
        await eventually("conflict") { rig.task.machine?.conflicts.isEmpty == false }
        #expect(rig.task.title == "Theirs" && rig.task.machine?.conflicts.map(\.text) == ["Mine"] && rig.task.machine?.conflicts.first?.field == "title")
        #expect(rig.store.refusal?.why == "It was changed elsewhere meanwhile. Your text is kept.")
        // Sent again, on the ticket as it is now.
        answer("PATCH \(rig.path)", 200, ["title": "Mine", "seq": 130])
        try await rig.domain.resend(conflict: rig.task.machine!.conflicts[0].id, on: TicketJSON.id.uuidString.lowercased())
        #expect(rig.task.title == "Mine" && rig.task.machine?.conflicts.isEmpty == true)
        #expect(rig.machine.last("PATCH \(rig.path)")?.headers["If-Match"] == "120")
    }

    @Test func textThatGotNoAnswerIsKeptToo() async throws {
        try await rig.live()
        rig.machine.fail("PATCH \(rig.path)", .timedOut)
        rig.store.edit(TicketJSON.id) { $0.brief = "A long text" }
        await eventually("kept") { rig.task.machine?.conflicts.isEmpty == false }
        #expect(rig.task.brief == "Use --resume." && rig.task.machine?.conflicts.map(\.text) == ["A long text"])
        rig.domain.dismiss(conflict: rig.task.machine!.conflicts[0].id, on: TicketJSON.id.uuidString.lowercased())
        #expect(rig.task.machine?.conflicts.isEmpty == true)
    }

    @Test func planFieldsGoToTheirOwnRoute() async throws {
        try await rig.live()
        answer("PATCH \(rig.path)/plan-fields", 200, ["day": nil, "startMinute": nil, "seq": 111])
        rig.store.schedule(TicketJSON.id, on: nil)
        await eventually("sent") { rig.machine.count("PATCH \(rig.path)/plan-fields") == 1 }
        #expect(rig.machine.last("PATCH \(rig.path)/plan-fields")?.json?["day"] == .null && rig.machine.count("PATCH \(rig.path)") == 0)
    }

    @Test func aNewTicketIsShownMadeOnceAndThenTheMachines() async throws {
        try await rig.live()
        rig.machine.hold("POST /tasks")
        let made = rig.store.addTask(title: "New", project: UUID(uuidString: TicketJSON.project), labels: ["agents"], checklist: ["step"])
        rig.store.edit(made.id) { $0.acceptance = [BoardCheck(text: "Works")] }
        #expect(rig.store.task(made.id)?.machine?.isPending == true && rig.store.task(made.id)?.columnId == "intake")
        let wire = made.id.uuidString.lowercased()
        answer("POST /tasks", 201, ["id": .string(wire), "title": "New", "number": 15, "criteria": ["Works"], "seq": 140])
        rig.machine.answer("POST /tasks/\(wire)/subtasks", 201, TicketJSON.text(["id": .string(made.checklist[0].id.uuidString.lowercased()), "taskId": .string(wire), "text": "step", "done": false, "order": 0, "seq": 141]))
        rig.machine.release("POST /tasks")
        await eventually("made") { rig.store.task(made.id)?.number == 15 && rig.store.task(made.id)?.checklist.count == 1 && rig.store.task(made.id)?.machine?.isPending == false }
        let sent = rig.machine.last("POST /tasks")
        #expect(rig.machine.count("POST /tasks") == 1 && sent?.headers["Idempotency-Key"] == "ticket:\(wire)" && sent?.json?["id"] == .string(wire))
        #expect(sent?.json?["criteria"] == ["Works"] && sent?.json?["labels"] == [.string(TicketJSON.label)] && sent?.json?["repo"] == "github.com/acme/app", "as it was when it went out")
    }

    @Test func aTicketThatWasntAnsweredIsNeverDropped() async throws {
        try await rig.live()
        rig.machine.fail("POST /tasks", .timedOut)
        let made = rig.store.addTask(title: "New")
        await eventually("unmade") { rig.backing.unmade[made.id] != nil }
        #expect(rig.store.task(made.id)?.title == "New" && rig.store.task(made.id)?.machine?.reason?.contains("hasn't answered") == true)
        rig.machine.fail("POST /tasks", nil)
        answer("POST /tasks", 200, ["id": .string(made.id.uuidString.lowercased()), "title": "New", "seq": 150])
        #expect(rig.store.task(made.id)?.machine?.unmade?.contains("hasn't answered") == true)
        #expect(BoardCardView.machineLine(rig.store.task(made.id)!.machine!, isDone: false)?.hasPrefix("Not made") == true && BoardCardView.footer(rig.store.task(made.id)!)?.opens == .edit)
        // The machine doesn't have it: no key of a ticket's is for it.
        let store = rig.store
        let runs = RunController(store: { store }, sessions: AgentSessionStore(makeTransport: { _, _, _, _, _ in FakeTransport() }, held: HookServer.HeldRequests()),
                                catalog: HarnessCatalog(pluginsFile: URL(fileURLWithPath: "/nonexistent")), device: "mac-1")
        #expect(TicketKeyFacts.of(rig.store.task(made.id), workspace: nil, board: rig.store.board, runs: runs, onBoard: true).ticket == nil)
        rig.store.tryAgain(made.id)
        await eventually("made") { rig.backing.unmade.isEmpty && rig.store.task(made.id)?.machine?.state == "draft" && rig.store.task(made.id)?.machine?.isPending == false }
        let keys = rig.machine.calls.filter { $0.key == "POST /tasks" }.map { $0.headers["Idempotency-Key"] }
        #expect(keys.count == 2 && keys[0] == keys[1], "the same request, made once")
    }

    /// Let go of, it is gone, and nothing is asked of the machine.
    @Test func oneThatWasntMadeIsLetGo() async throws {
        try await rig.live()
        rig.machine.fail("POST /tasks", .timedOut)
        let made = rig.store.addTask(title: "New")
        await eventually("unmade") { rig.store.task(made.id)?.machine?.unmade != nil }
        let sent = rig.machine.calls.count
        rig.store.letGo(made.id)
        #expect(rig.store.task(made.id) == nil && rig.backing.unmade.isEmpty && rig.machine.calls.count == sent)
        // One the machine has isn't let go of.
        rig.store.letGo(TicketJSON.id)
        #expect(rig.store.task(TicketJSON.id) != nil)
    }

    @Test func aDragIsTheMachinesMoveOrSaysWhyNot() async throws {
        try await rig.live()
        #expect(!rig.store.place(TicketJSON.id, to: .build))
        #expect(rig.store.refusal?.why == "A ticket starts in Triage. Move it there to start it." && rig.task.columnId == "intake")
        answer("POST \(rig.path)/move", 200, ["state": "triage", "column": "Triage", "running": true, "seq": 160])
        #expect(rig.store.place(TicketJSON.id, to: .triage))
        await eventually("moved") { rig.task.columnId == "triage" }
        #expect(rig.machine.last("POST \(rig.path)/move")?.headers["If-Match"] == "100" && rig.machine.last("POST \(rig.path)/move")?.json == ["to": "Triage"])
    }

    /// A drop inside a stage is only your order of it: one `board_order` row for all projects, the machine never reads it.
    @Test func aDropInsideAStageIsYourOrderKeptOnTheMachine() async throws {
        let rig = MachineBoardRig(tickets: [TicketJSON.wire(), TicketJSON.wire(["id": "0f8c1d1e-0000-4000-8000-000000000015", "number": 15, "seq": 101])])
        rig.machine.respond("POST /planner/board_order") { call in
            (201, TicketJSON.text(.object(["id": call.json!["id"]!, "seq": 200, "projectId": nil, "column": call.json!["column"]!, "ids": call.json!["ids"]!])))
        }
        try await rig.live()
        let other = UUID(uuidString: "0F8C1D1E-0000-4000-8000-000000000015")!
        #expect(rig.store.place(other, to: .intake, before: TicketJSON.id), "a drop on its own stage is never refused")
        #expect(rig.store.board.tasks.filter { $0.columnId == "intake" }.sorted { $0.order < $1.order }.map(\.id) == [other, TicketJSON.id])
        await eventually("sent") { rig.machine.count("POST /planner/board_order") == 1 }
        let sent = rig.machine.last("POST /planner/board_order")?.json
        #expect(sent?["column"] == "Intake" && sent?["projectId"] == .null)
        #expect(sent?["ids"] == [.string(other.uuidString.lowercased()), .string(TicketJSON.id.uuidString.lowercased())])
        #expect(!rig.machine.requests.contains { $0.hasPrefix("PATCH") && $0.contains("/tasks/") }, "the ticket's own `order` is never written")
        await eventually("kept") { rig.store.board.columnOrder["intake"]?.first == other }
    }

    @Test func aMoveThatAsksWaitsForYourYes() async throws {
        rig.machine.answer("GET /tasks", 200, TicketJSON.text([TicketJSON.wire(["state": "awaiting_ship", "column": "Ship", "waitingOnYou": true, "gate": ["id": "g1", "state": "awaiting_ship", "requested": [:]],
            "moves": [TicketJSON.move("Done", confirm: "This merges the pull request."), TicketJSON.move("Evidence")]])]))
        try await rig.live()
        #expect(rig.store.place(TicketJSON.id, to: .done))
        let ask = try #require(rig.store.asking)
        #expect(ask.message == "This merges the pull request." && ask.destructive && rig.machine.count("POST \(rig.path)/move") == 0)
        answer("POST \(rig.path)/move", 200, ["state": "closed", "column": "Done", "seq": 170])
        ask.yes(nil)
        await eventually("moved") { rig.task.isDone }
        #expect(rig.machine.last("POST \(rig.path)/move")?.json == ["to": "Done", "confirm": true])
        rig.store.clearAsking()
    }

    /// The ticket moved meanwhile: it is shown as it is now, and nothing is sent again.
    @Test func aMoveOnAnOldTicketShowsItAsItIs() async throws {
        try await rig.live()
        rig.machine.answer("POST \(rig.path)/move", 409, TicketJSON.text(["error": "stale_seq", "message": "It moved meanwhile.", "current": TicketJSON.wire(["state": "triage", "column": "Triage", "seq": 180])]))
        _ = rig.store.place(TicketJSON.id, to: .triage)
        await eventually("shown") { rig.task.columnId == "triage" }
        #expect(rig.store.refusal?.why == "It moved meanwhile." && rig.machine.count("POST \(rig.path)/move") == 1)
    }

    @Test func approveOpensTheTicketAndNothingElse() async throws {
        try await rig.live()
        rig.store.approve(TicketJSON.id)
        #expect(rig.seen.opened == [TicketJSON.id] && !rig.machine.requests.contains { $0.hasPrefix("POST") })
    }

    @Test func aDeleteAsksFirst() async throws {
        try await rig.live()
        rig.store.delete(TicketJSON.id)
        let ask = try #require(rig.store.asking)
        #expect(ask.title == "Delete LUNA-14?" && ask.destructive && rig.store.task(TicketJSON.id) != nil)
        rig.machine.answer("DELETE \(rig.path)", 204, "")
        ask.yes(nil)
        await eventually("gone") { rig.store.task(TicketJSON.id) == nil }
        #expect(rig.store.task(TicketJSON.id) == nil)
    }

    @Test func downNothingIsSentAndWhatWasReadStays() async throws {
        try await rig.live()
        rig.down()
        rig.store.edit(TicketJSON.id) { $0.title = "Mine" }
        rig.store.addTask(title: "New")
        #expect(!rig.store.place(TicketJSON.id, to: .triage))
        rig.store.delete(TicketJSON.id)
        #expect(rig.task.title == "Resume sessions" && rig.store.board.tasks.count == 1 && rig.store.asking == nil)
        #expect(rig.store.refusal?.why.contains("isn't running") == true && rig.store.board.machine?.readOnly != nil)
        try await Task.sleep(for: .milliseconds(40))
        #expect(!rig.machine.requests.contains { !$0.hasPrefix("GET") }, "never sent, never kept for later")
        // What is this Mac's still can be.
        rig.store.edit(TicketJSON.id) { $0.model = "m" }
        rig.store.addActual(seconds: 60, to: TicketJSON.id, on: "2026-12-01")
        #expect(rig.task.model == "m" && rig.seen.focused.map(\.1) == [60])
    }

    @Test func aFailedReadIsSaidApartFromOneUnderWay() async throws {
        try await rig.live()
        #expect(rig.store.board.machine?.failure == nil)
        // Reading again: nothing can be changed, but nothing failed.
        rig.domain.statusChanged(.connecting)
        #expect(rig.store.board.machine?.readOnly != nil && rig.store.board.machine?.failure == nil)
        rig.down("The board couldn't be read: 500.")
        #expect(rig.store.board.machine?.failure == "The board couldn't be read: 500.")
        try await rig.live()
        #expect(rig.store.board.machine?.failure == nil)
    }

    @Test func theBoardLastReadIsShownReadOnlyUntilTheMachineIs() async throws {
        try await rig.live()
        rig.store.flush()
        let again = MachineBoardRig(cache: rig.cache.read())
        again.down()
        #expect(again.store.task(TicketJSON.id)?.title == "Resume sessions" && again.store.board.machine?.readOnly?.contains("isn't running") == true)
        again.store.edit(TicketJSON.id) { $0.title = "Mine" }
        #expect(again.store.task(TicketJSON.id)?.title == "Resume sessions")
        try await again.live()
        #expect(again.store.board.machine?.readOnly == nil)
    }

    @Test func thisMacsPartIsKeptAcrossALaunch() async throws {
        try await rig.live()
        rig.store.edit(TicketJSON.id) { $0.engine = .codex }
        rig.store.setView(BoardViewOptions.forTests)
        rig.store.flush()
        let decoded = try JSONDecoder.iso.decode(MachineBoardLocal.self, from: #require(rig.local.read()))
        #expect(decoded.tickets[TicketJSON.id]?.engine == .codex && decoded.view == BoardViewOptions.forTests)
        // The view is the planner's client on the machine (Addendum 1); nothing else of this Mac's goes.
        #expect(!rig.machine.requests.contains { $0.hasPrefix("PATCH") && $0 != "PATCH /settings/planner" })
    }

    @Test func aLabelIsMadeBeforeTheTicketThatWearsIt() async throws {
        try await rig.live()
        rig.machine.respond("POST /planner/label") { call in (201, TicketJSON.text(.object(["id": call.json!["id"]!, "seq": 200, "name": "deep", "hue": 1]))) }
        answer("PATCH \(rig.path)/plan-fields", 200, ["seq": 201])
        rig.store.ensureLabels(["deep"])
        rig.store.edit(TicketJSON.id) { $0.labels = ["agents", "deep"] }
        #expect(rig.task.labels == ["agents", "deep"] && rig.store.board.labels.map(\.name).contains("deep"))
        await eventually("sent") { rig.machine.count("PATCH \(rig.path)/plan-fields") == 1 }
        let order = rig.machine.requests.filter { !$0.hasPrefix("GET") }
        #expect(order == ["POST /planner/label", "PATCH \(rig.path)/plan-fields"])
        let id = rig.machine.last("POST /planner/label")!.json!["id"]!
        #expect(rig.machine.last("PATCH \(rig.path)/plan-fields")?.json?["labels"] == [.string(TicketJSON.label), id])
    }

    /// The machine numbers its own: a project picked here spends none of this Mac's.
    @Test func aProjectPickedHereSpendsNoNumber() async throws {
        try await rig.live()
        let other = BoardProject(name: "Other")
        rig.store.update { $0.projects.append(other) }
        let was = rig.task.number
        rig.store.moveToProject(TicketJSON.id, other.id)
        #expect(rig.task.projectId == other.id && rig.task.number == was)
    }

    @Test func commentsAndStepsAreSentAndKept() async throws {
        try await rig.live()
        rig.machine.respond("POST \(rig.path)/comments") { call in
            (201, TicketJSON.text(.object(["id": call.json!["id"]!, "taskId": .string(TicketJSON.id.uuidString.lowercased()), "author": "person", "name": nil, "body": call.json!["body"]!, "kind": "note", "at": "2026-12-01T11:00:00Z", "seq": 210])))
        }
        rig.store.comment(on: TicketJSON.id, BoardComment(author: .you, body: "Looks good"))
        #expect(rig.task.comments.map(\.body) == ["Looks good"])
        await eventually("kept") { rig.domain.notes.comments(of: TicketJSON.id.uuidString.lowercased()).count == 1 }
        #expect(rig.task.comments.map(\.body) == ["Looks good"])
        // Luna's own status lines about this Mac aren't the machine's.
        rig.store.comment(on: TicketJSON.id, BoardComment(author: .luna, body: "Did not start", kind: .status))
        try await Task.sleep(for: .milliseconds(30))
        #expect(rig.machine.count("POST \(rig.path)/comments") == 1)
    }

    @Test func aRefusedPlannerChangeIsTakenBackAndSaid() async throws {
        try await rig.live()
        rig.machine.answer("PATCH /planner/project/\(TicketJSON.project)", 409, #"{"error":"stale_seq","message":"The name changed."}"#)
        rig.store.editProject(UUID(uuidString: TicketJSON.project)!) { $0.name = "Moon" }
        #expect(rig.store.board.projects[0].name == "Moon")
        await eventually("taken back") { rig.store.board.projects[0].name == "Luna" }
        #expect(rig.store.refusal?.why == "The name changed.")
    }

    @Test func settingsAndTheDayAreSentOnTheirRev() async throws {
        try await rig.live()
        rig.machine.answer("PATCH /settings/planner", 200, #"{"area":"planner","rev":4,"enabled":true,"values":{"workdayMinutes":400}}"#)
        rig.machine.answer("POST /planner/day", 201, #"{"id":"2026-12-01","seq":220,"plannedAt":"2026-12-01T09:00:00Z","shutDownAt":null}"#)
        var settings = rig.store.board.settings
        settings.workdayMinutes = 400
        rig.store.setSettings(settings)
        rig.store.markPlanned(on: "2026-12-01")
        await eventually("sent") { rig.machine.count("POST /planner/day") == 1 && rig.store.board.settings.plannedOn == "2026-12-01" }
        #expect(rig.machine.last("PATCH /settings/planner")?.headers["If-Match"] == "3" && rig.store.board.settings.workdayMinutes == 400)
    }

    @Test func startIsThePipelinesWhenTheMachineAllowsIt() async throws {
        try await rig.live()
        answer("POST \(rig.path)/start", 200, ["state": "triage", "column": "Triage", "running": true, "seq": 230])
        #expect(rig.backing.start(TicketJSON.id))
        await eventually("started") { rig.task.columnId == "triage" }
        rig.says(["state": "triage", "column": "Triage", "actions": [TicketJSON.action("start", "The ticket has started.")]], seq: 231)
        #expect(!rig.backing.start(TicketJSON.id) && rig.store.refusal?.why == "The ticket has started.")
    }

}

extension BoardViewOptions {
    static var forTests: BoardViewOptions { var v = BoardViewOptions(); v.layout = .list; return v }
}

extension JSONDecoder {
    static var iso: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }
}

/// What already happened, told once the machine is there.
@MainActor
struct MachineReportsTests {
    private final class Store: OutboxStore, @unchecked Sendable {
        var data: Data?
        func load() throws -> Data? { data }
        func save(_ data: Data) throws { self.data = data }
        func setAside(_ data: Data) throws -> String { "aside" }
    }

    private let machine = FakeMachine()
    private let file = Store()
    private var client: MachineClient { MachineClient(transport: machine, tokens: { _ in "t" }) }

    @Test func itWaitsForTheMachineAndGoesInOrder() async {
        var up = false
        let c = client
        let reports = MachineReports(store: file, client: { up ? c : nil })
        reports.focus(TicketJSON.id, seconds: 600, day: "2026-12-01")
        reports.report(TicketJSON.id, session: UUID(), stage: .build, status: .working, costUsd: 0.5)
        #expect(reports.pending == 2 && machine.requests.isEmpty)
        // Luna quits and comes back: both are still there.
        let again = MachineReports(store: file, client: { up ? c : nil })
        #expect(again.pending == 2)
        machine.answer("POST /planner/focus", 201, "{}")
        let path = "PATCH /tasks/\(TicketJSON.id.uuidString.lowercased())/session"
        machine.answer(path, 200, TicketJSON.text(TicketJSON.wire()))
        up = true
        again.pump()
        await eventually("told") { again.pending == 0 }
        #expect(machine.requests == ["POST /planner/focus", path])
        let body = machine.last(path)?.json
        #expect(body?["stage"] == "Build" && body?["status"] == "working" && body?["costUsd"] == 0.5 && body?["reportKey"]?.string?.isEmpty == false && body?["summary"] == nil)
        #expect(machine.last("POST /planner/focus")?.headers["Idempotency-Key"] == machine.last("POST /planner/focus")?.json?["id"]?.string)
    }

    @Test func oneTheMachineNeverTakesIsLetGoAndSaid() async {
        var said: [String] = []
        let c = client
        let reports = MachineReports(store: file, client: { c }, say: { said.append($0) })
        let path = "PATCH /tasks/\(TicketJSON.id.uuidString.lowercased())/session"
        machine.answer(path, 409, #"{"error":"session_mismatch","message":"The session ended."}"#)
        machine.answer("POST /planner/focus", 201, "{}")
        reports.report(TicketJSON.id, session: UUID(), status: .done)
        reports.focus(TicketJSON.id, seconds: 60, day: "2026-12-01")
        await eventually("told") { reports.pending == 0 }
        #expect(said == ["The Harness didn't take a session's report: The session ended."] && machine.count("POST /planner/focus") == 1)
    }

    @Test func oneThatDidntGoStaysFirst() async throws {
        let c = client
        let reports = MachineReports(store: file, client: { c })
        machine.answer("POST /planner/focus", 503, #"{"error":"busy","message":"later"}"#)
        reports.focus(TicketJSON.id, seconds: 60, day: "2026-12-01")
        await eventually("tried") { machine.count("POST /planner/focus") == 1 }
        try await Task.sleep(for: .milliseconds(30))
        #expect(reports.pending == 1 && machine.count("POST /planner/focus") == 1, "tried again once something is heard")
        machine.answer("POST /planner/focus", 201, "{}")
        reports.pump()
        await eventually("told") { reports.pending == 0 }
    }
}
