import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The machine's tickets and planner as a board.
@MainActor
struct MachineBoardMapTests {
    @Test func aTicketIsACardWhereTheMachineSaysItIs() async throws {
        let rig = MachineBoardRig()
        try await rig.live()
        let t = rig.task, b = rig.store.board
        #expect(t.title == "Resume sessions" && t.brief == "Use --resume." && t.acceptance.map(\.text) == ["The row comes back"])
        #expect(t.number == 14 && b.displayId(of: t) == "LUNA-14" && t.labels == ["agents"] && t.priority == .high)
        #expect(t.estimateMinutes == 45 && t.day == "2026-12-01" && t.startMinute == 540)
        #expect(b.machine != nil && b.machine?.readOnly == nil && t.machine?.state == "draft" && t.machine?.action("start")?.allowed == true)
        #expect(BoardStage.allCases.map(\.name) == ["Intake", "Triage", "Plan", "Build", "Verify", "Evidence", "Ship", "Done"] && b.collapsed == [.done])
        #expect(BoardStage.Group.allCases.map(\.label) == ["Planning", "Make", "Ship"] && BoardStage.Group.allCases.map { g in BoardStage.allCases.filter { $0.group == g }.count } == [3, 3, 2])
        #expect(b.project(t.projectId)?.monthBudgetUSD == 20 && b.settings.workdayMinutes == 300 && b.settings.plannedOn == "2026-11-30")
    }

    @Test(arguments: zip(MachineColumn.allCases.filter { $0 != .unknown }, BoardStage.allCases))
    func eachColumnIsAStage(_ column: MachineColumn, _ stage: BoardStage) {
        #expect(MachineBoardMap.stage(column) == stage && MachineBoardMap.column(stage) == column)
    }

    @Test func aTicketThatEndedIsDone() {
        let source = MachineBoardMap.Source(tickets: ["t": TicketJSON.ticket(["state": "closed", "column": "Done", "completedAt": "2026-12-01T12:00:00Z"])])
        let t = MachineBoardMap.board(source).tasks[0]
        #expect(t.isDone && t.completedAt == MachineBoardMap.date("2026-12-01T12:00:00Z") && t.machine?.isEnded == true)
    }

    @Test func itsGateItsSessionAndItsBudgetAreSaid() {
        let t = MachineBoardMap.board(.init(tickets: ["t": TicketJSON.ticket([
            "state": "awaiting_approval", "column": "Plan", "waitingOnYou": true, "gate": ["id": "g1", "state": "awaiting_approval", "requested": ["brief": "b"]],
            "hold": ["kind": "budget", "scope": "project", "spentUsd": 8.4, "limitUsd": 8],
            "session": ["sessionId": "s1", "agent": "codex", "status": "waiting", "pr": ["repo": "github.com/acme/app", "number": 9, "state": "open"], "checks": ["state": "passing", "passed": 2, "total": 2]],
        ])])).tasks[0]
        #expect(t.columnId == "plan" && t.machine?.question == "Approve the plan?" && t.machine?.gate == "g1")
        #expect(t.machine?.hold == "Paused for its project's month: $8.40 of $8.00" && t.machine?.session?.agent == "Codex")
        #expect(t.pullRequest?.url.absoluteString == "https://github.com/acme/app/pull/9" && t.pullRequest?.checks == .passing)
    }

    @Test func aTriagedTicketShowsTriagesPriorityUntilYouSetOne() {
        let record: WireValue = ["kind": "bug", "size": "S", "typeOfWork": "backend", "urgencyDetail": ["priority": "P2"]]
        let t = MachineBoardMap.board(.init(tickets: ["t": TicketJSON.ticket(["manualPriority": "none", "record": record])])).tasks[0]
        #expect(t.priority == .none, "the manual one stays what you set: none")
        #expect(t.effectivePriority == .medium && t.priorityFromTriage == "P2")
        let set = MachineBoardMap.board(.init(tickets: ["t": TicketJSON.ticket(["manualPriority": "low", "record": record])])).tasks[0]
        #expect(set.effectivePriority == .low && set.priorityFromTriage == nil, "manual wins when set")
        let none = MachineBoardMap.board(.init(tickets: ["t": TicketJSON.ticket(["manualPriority": "none"])])).tasks[0]
        #expect(none.effectivePriority == .none && none.priorityFromTriage == nil)
        #expect(TaskWords.priorityLine(t) == "Medium · from triage P2" && TaskWords.priorityLine(set) == "Low" && TaskWords.priorityLine(none) == "No priority")
        #expect(["P0", "P1", "P2", "P3"].map { BoardPriority.triage($0) } == [.urgent, .high, .medium, .low] && BoardPriority.triage("P9") == nil)
    }

    /// Drawn again, nothing is another: a card keeps its place and its identity.
    @Test func theSameTicketIsTheSameCard() {
        let source = MachineBoardMap.Source(tickets: ["t": TicketJSON.ticket()])
        #expect(MachineBoardMap.board(source) == MachineBoardMap.board(source))
    }

    @Test func whatIsThisMacsIsKeptBesideIt() {
        var source = MachineBoardMap.Source(tickets: ["t": TicketJSON.ticket()])
        source.local.tickets[TicketJSON.id] = .init(kind: .bug, agent: .codex, model: "m", runs: [BoardRun(id: UUID(), agentSessionId: nil, kind: .codex, startedAt: .distantPast)])
        let b = MachineBoardMap.board(source)
        #expect(b.tasks[0].kind == .bug && b.tasks[0].agent == .codex && b.tasks[0].runs.count == 1)
        var back = MachineBoardLocal()
        back.take(from: b)
        #expect(back.tickets == source.local.tickets)
    }

    /// A project the Harness switched off is paused on the board; one an older Harness says nothing of is on.
    @Test func aProjectSwitchedOffIsPaused() throws {
        let id = TicketJSON.project
        var planner = PlannerBook()
        planner.heard(.entityUpdated(StreamEntity(kind: .project, id: id, seq: 1, value: ["id": .string(id), "name": "Luna", "archived": false])))
        #expect(try #require(MachineBoardMap.board(MachineBoardMap.Source(planner: planner)).projects.first).paused == false)
        planner.heard(.entityUpdated(StreamEntity(kind: .project, id: id, seq: 2, value: ["id": .string(id), "name": "Luna", "archived": false, "active": false])))
        #expect(try #require(MachineBoardMap.board(MachineBoardMap.Source(planner: planner)).projects.first).paused)
    }

    /// What an earlier Luna kept of a project's run choices on this Mac is read by no one: the project is what the machine says.
    @Test func anOldLocalFilesProjectValuesAreNeverRead() throws {
        let id = TicketJSON.project
        let old = #"{"projects":{"\#(id.uppercased())":{"model":"old","maxRuns":9}},"tickets":{}}"#
        var planner = PlannerBook()
        planner.heard(.entityUpdated(StreamEntity(kind: .project, id: id, seq: 1, value: ["id": .string(id), "name": "Luna", "prefix": "LUNA", "hue": 2, "archived": false])))
        var source = MachineBoardMap.Source(planner: planner)
        source.local = try JSONDecoder().decode(MachineBoardLocal.self, from: Data(old.utf8))
        let p = try #require(MachineBoardMap.board(source).projects.first)
        #expect(p.model == nil && p.maxRuns == BoardProject(name: "x").maxRuns)
        planner.heard(.entityUpdated(StreamEntity(kind: .project, id: id, seq: 2, value: ["id": .string(id), "name": "Luna", "client": ["maxRuns": 5, "model": "m"]])))
        source.planner = planner
        let kept = try #require(MachineBoardMap.board(source).projects.first)
        #expect(kept.model == "m" && kept.maxRuns == 5, "its client on the machine is what applies")
    }

    /// A recurrence's own template isn't one of the list, and a rule this build can't read makes none.
    @Test func recurrencesCarryTheirTemplate() throws {
        var planner = PlannerBook()
        func add(_ kind: StreamEntity.Kind, _ id: String, _ value: WireValue) { planner.heard(.entityUpdated(StreamEntity(kind: kind, id: id, seq: 1, value: value))) }
        let t1 = UUID().uuidString.lowercased(), t2 = UUID().uuidString.lowercased(), r = UUID().uuidString.lowercased(), later = UUID().uuidString.lowercased()
        add(.template, t1, ["id": .string(t1), "title": "Standup"])
        add(.template, t2, ["id": .string(t2), "title": "Release"])
        add(.recurrence, r, ["id": .string(r), "rule": ["kind": "weekly", "days": [2, 4]], "startDay": "2026-12-01", "atMinute": 540, "templateId": .string(t1)])
        add(.recurrence, later, ["id": .string(later), "rule": ["kind": "lunar"], "startDay": "2026-12-01", "templateId": .string(t1)])
        let b = MachineBoardMap.board(.init(planner: planner))
        #expect(b.templates.map(\.title) == ["Release"] && b.recurrences.map(\.rule) == [.weekly([2, 4])] && b.recurrences[0].template.title == "Standup")
    }

    @Test func aMoveOfTheMachinesIsItsOwnAndSaysWhyNot() async throws {
        let rig = MachineBoardRig()
        try await rig.live()
        let t = rig.task, b = rig.store.board
        #expect(BoardLogic.moveRefusal(t, to: .triage, in: b) == nil && BoardLogic.moveRefusal(t, to: .build, in: b) == "A ticket starts in Triage. Move it there to start it.")
        #expect(BoardLogic.reachable(t, in: b) == [.intake, .triage])
        #expect(BoardLogic.dropLine(t, to: .triage, in: b) == "Intake → Triage")
        #expect(BoardLogic.dropLine(t, to: .plan, in: b) == "Intake → Plan · A ticket starts in Triage. Move it there to start it.")
        #expect(!BoardLogic.canApprove(t))
        rig.down()
        #expect(BoardLogic.moveRefusal(rig.task, to: .triage, in: rig.store.board) != nil)
        #expect(BoardLogic.dropLine(rig.task, to: .triage, in: rig.store.board)?.contains("isn't running") == true)
    }
}

/// What a change of the board asks of the machine.
struct MachineBoardChangesTests {
    private let label = "l-agents"
    private func ticket() -> BoardTask {
        var t = BoardTask(number: 1, title: "T", brief: "B", columnId: "intake", labels: ["agents"], order: 1)
        t.acceptance = [BoardCheck(text: "A")]
        return t
    }

    private func board(_ tasks: [BoardTask]) -> Board {
        var b = Board()
        b.tasks = tasks
        b.labels = [BoardLabel(name: "agents", hue: 0)]
        return b
    }

    private func changes(_ a: Board, _ change: (inout Board) -> Void) -> [MachineBoardChange] {
        var b = a, ids = MachineBoardChanges.Ids(labels: ["agents": label], new: { "new" })
        change(&b)
        return MachineBoardChanges.between(a, b, ids: &ids)
    }

    @Test func onlyWhatChangedOfATicketIsSent() {
        let t = ticket(), b = board([t])
        #expect(changes(b) { _ in }.isEmpty)
        #expect(changes(b) { $0.tasks[0].title = "U"; $0.tasks[0].estimateMinutes = 30 } == [.edit(t.id, ["title": "U", "estimateMinutes": 30])])
        #expect(changes(b) { $0.tasks[0].labels = [] } == [.edit(t.id, ["labels": []])])
        #expect(changes(b) { $0.tasks[0].acceptance.append(BoardCheck(text: "B")) } == [.edit(t.id, ["criteria": ["A", "B"]])])
        #expect(changes(b) { $0.tasks[0].day = "2026-12-01"; $0.tasks[0].priority = .urgent } == [.edit(t.id, ["day": "2026-12-01", "manualPriority": "urgent"])])
    }

    /// Triage's priority is read, never written: a later save of the same card sends nothing of it.
    @Test func triagesPriorityNeverLeaksAsAManualOne() {
        let record: WireValue = ["kind": "bug", "size": "S", "urgencyDetail": ["priority": "P2"]]
        let task = MachineBoardMap.board(.init(tickets: ["t": TicketJSON.ticket(["manualPriority": "none", "record": record])])).tasks[0]
        #expect(task.effectivePriority == .medium)
        let b = board([task])
        #expect(changes(b) { _ in }.isEmpty)
        #expect(changes(b) { $0.tasks[0].title = "U" } == [.edit(task.id, ["title": "U"])])
        #expect(changes(b) { $0.tasks[0].priority = .high } == [.edit(task.id, ["manualPriority": "high"])])
        #expect(MachineBoardChanges.fields(task, labels: [:])["manualPriority"] == "none")
    }

    /// This Mac's alone: what a session runs on, where its runs are.
    @Test func whatIsThisMacsAsksNothing() {
        let b = board([ticket()])
        #expect(changes(b) { b in
            b.tasks[0].engine = .codex; b.tasks[0].model = "m"; b.tasks[0].kind = .bug; b.tasks[0].runs = [BoardRun(id: UUID(), agentSessionId: nil, kind: .codex, startedAt: Date())]
            b.tasks[0].activity.append(BoardActivity(who: "You", what: "x")); b.tasks[0].updatedAt = Date()
            b.focusBlocks = [BoardFocusBlock(day: "d", startMinute: 1, minutes: 2)]
            b.tasks[0].comments.append(BoardComment(author: .luna, body: "Did not start"))
        }.isEmpty)
    }

    /// Luna's own display data goes to the planner's client, whole, which the machine never reads (Addendum 1).
    @Test func howTheBoardLooksIsThePlannersClient() {
        let b = board([ticket()])
        let sent = changes(b) { b in b.view.layout = .list; b.settings.dueDates = false }
        guard sent.count == 1, case .settings(let values) = sent[0], case .object(let client)? = values["client"] else { Issue.record("one client: \(sent)"); return }
        #expect(values.keys.sorted() == ["client"] && client["dueDates"] == false && client["boardView"] != nil)
    }

    @Test func stepsCommentsAndFocusAreEachTheirOwn() {
        var t = ticket()
        let one = BoardCheck(text: "one")
        t.checklist = [one]
        let b = board([t])
        let two = BoardCheck(text: "two")
        #expect(changes(b) { $0.tasks[0].checklist[0].done = true } == [.editSubtask(t.id, one.id, ["done": true])])
        #expect(changes(b) { $0.tasks[0].checklist.append(two) } == [.addSubtask(t.id, two, order: 1)])
        #expect(changes(b) { $0.tasks[0].checklist = [] } == [.deleteSubtask(t.id, one.id)])
        let c = BoardComment(author: .you, body: "Hi")
        #expect(changes(b) { $0.tasks[0].comments.append(c) } == [.comment(t.id, c)])
        #expect(changes(b) { $0.tasks[0].actualSeconds = 600; $0.tasks[0].focusLog = ["2026-12-01": 600] } == [.focus(t.id, seconds: 600, day: "2026-12-01")])
    }

    @Test func whatTheMachineDecidesIsRefusedNotSent() {
        var t = ticket()
        t.actualSeconds = 600
        let b = board([t])
        #expect(changes(b) { $0.tasks[0].acceptance[0].done = true } == [.refused("The Harness checks the criteria itself.")])
        #expect(changes(b) { $0.tasks[0].actualSeconds = 300 } == [.refused("The Harness counts time from focus.")])
    }

    @Test func labelsAreMadeRenamedAndRemovedByTheirIds() {
        let b = board([ticket()])
        #expect(changes(b) { $0.labels.append(BoardLabel(name: "deep", hue: 3)); $0.tasks[0].labels.append("deep") }
            == [.make(.label, id: "new", ["name": "deep", "hue": 3, "excludedFromCapacity": false]), .edit(b.tasks[0].id, ["labels": [.string(label), "new"]])])
        #expect(changes(b) { $0.labels[0].name = "bots"; $0.tasks[0].labels = ["bots"] } == [.change(.label, id: label, ["name": "bots"])], "its tickets wear it by id")
        #expect(changes(b) { $0.labels[0].hue = 4 } == [.change(.label, id: label, ["hue": 4])])
        #expect(changes(b) { $0.labels = []; $0.tasks[0].labels = [] }.first == .remove(.label, id: label))
    }

    @Test func aNewTicketIsOneRequestWithItsOwnId() {
        let b = board([])
        var t = ticket()
        t.startMinute = 540
        t.day = "2026-12-01"
        #expect(changes(b) { $0.tasks = [t] } == [.create(t)])
        let draft = MachineBoardChanges.draft(t, repo: "github.com/acme/app", labels: ["agents": label])
        #expect(draft.id == t.id.uuidString.lowercased() && draft.labels == [label] && draft.criteria == ["A"] && draft.startMinute == 540 && draft.repo == "github.com/acme/app" && draft.start == nil)
    }

    /// Its template is there before a recurrence that names it, and goes after.
    @Test func aRecurrenceComesAfterItsTemplate() {
        let b = board([])
        let r = BoardRecurrence(rule: .everyNDays(2), startDay: "2026-12-01", template: BoardTemplate(title: "Standup"))
        let made = changes(b) { $0.recurrences = [r] }
        guard made.count == 2, case .make(.template, let tid, _) = made[0], case .make(.recurrence, let rid, let fields) = made[1] else { Issue.record("\(made)"); return }
        #expect(tid == r.template.id.uuidString.lowercased() && rid == r.id.uuidString.lowercased() && fields["rule"] == ["kind": "everyNDays", "n": 2] && fields["templateId"] == .string(tid))
        var with = b
        with.recurrences = [r]
        let gone = changes(with) { $0.recurrences = [] }
        #expect(gone == [.remove(.recurrence, id: rid), .remove(.template, id: tid)])
    }

    @Test func theDayAndThePlannersSettingsAreTheMachines() {
        let b = board([])
        #expect(changes(b) { $0.settings.plannedOn = "2026-12-01"; $0.settings.workdayMinutes = 400 }
            == [.settings(["workdayMinutes": 400]), .change(.day, id: "2026-12-01", ["plannedAt": "now"])])
    }

    @Test func aProjectsBudgetIsItsOwnRoute() {
        var b = board([])
        let p = BoardProject(name: "Luna")
        b.projects = [p]
        #expect(changes(b) { $0.projects[0].monthBudgetUSD = 30; $0.projects[0].name = "Moon" }
            == [.change(.project, id: p.id.uuidString.lowercased(), ["name": "Moon"]), .budget(project: p.id, 30)])
        // What a session Luna starts runs with is the project's client on the machine.
        let client = changes(b) { $0.projects[0].maxRuns = 5; $0.projects[0].model = "m" }
        guard client.count == 1, case .change(.project, _, let fields) = client[0], case .object(let o)? = fields["client"] else { Issue.record("its client: \(client)"); return }
        #expect(fields.keys.sorted() == ["client"] && o["maxRuns"] == 5 && o["model"] == "m")
    }
}
