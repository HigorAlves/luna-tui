import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The board is the machine's, and people find their way round it by label and project: each the machine's
/// planner entity, kept by id under the names Luna shows. Settings → Machine → Tickets & Planner's labels
/// screen, the board's Filter menu, its tokens and saved views, New task's project and what a refusal says.
@MainActor
@Suite(.serialized)
struct MachineLabelsProjectsTests {
    let rig = MachineBoardRig()
    var labelPath: String { "/planner/label/\(TicketJSON.label)" }
    var projectId: UUID { UUID(uuidString: TicketJSON.project)! }

    @Test func aLabelIsThePlannersEntityAndARenameKeepsItsTickets() async throws {
        try await rig.live()
        #expect(rig.store.board.labels.map(\.name) == ["agents"] && rig.task.labels == ["agents"])
        #expect(rig.store.uses(ofLabel: "agents") == 1)
        rig.machine.respond("PATCH \(labelPath)") { _ in (200, TicketJSON.text(["id": .string(TicketJSON.label), "seq": 210, "name": "agent work", "hue": 0, "excludedFromCapacity": false])) }
        #expect(rig.store.renameLabel("agents", to: "agent work"))
        await eventually("renamed") { rig.machine.count("PATCH \(labelPath)") == 1 }
        #expect(rig.machine.last("PATCH \(labelPath)")?.json == ["name": "agent work"])
        #expect(rig.task.labels == ["agent work"])
        // The ticket wears the label's id: a rename sends nothing of it.
        #expect(rig.machine.count("PATCH \(rig.path)/plan-fields") == 0 && rig.machine.count("PATCH \(rig.path)") == 0)
    }

    @Test func aLabelsColourAndWhetherItCountsAreItsFields() async throws {
        try await rig.live()
        rig.machine.respond("PATCH \(labelPath)") { _ in (200, TicketJSON.text(["id": .string(TicketJSON.label), "seq": 211, "name": "agents", "hue": 3, "excludedFromCapacity": true])) }
        rig.store.editLabel("agents") { $0.hue = 3; $0.excludedFromCapacity = true }
        await eventually("sent") { rig.machine.count("PATCH \(labelPath)") == 1 }
        #expect(rig.machine.last("PATCH \(labelPath)")?.json == ["hue": 3, "excludedFromCapacity": true])
    }

    @Test func deletingALabelIsTheMachinesAndARefusalIsSaid() async throws {
        try await rig.live()
        rig.machine.answer("DELETE \(labelPath)", 409, #"{"error":"label_in_use","message":"The machine keeps agents while 1 ticket wears it."}"#)
        rig.machine.answer("PATCH \(rig.path)/plan-fields", 200, TicketJSON.text(TicketJSON.wire(["labels": [], "seq": 160])))
        rig.store.deleteLabel("agents")
        await eventually("asked") { rig.machine.count("DELETE \(labelPath)") == 1 }
        await eventually("refused") { rig.store.refusal?.why.contains("keeps agents") == true }
        // The label stays the machine's, as it says: back in the list once the board is read again.
        await eventually("back") { rig.store.board.labels.contains { $0.name == "agents" } }
    }

    @Test func projectsAreThePlannersOnesAndNewTaskLandsWithThemAndItsLabels() async throws {
        try await rig.live()
        #expect(rig.store.board.projects.map(\.name) == ["Luna"] && rig.store.board.projects.first?.id == projectId && rig.task.projectId == projectId)
        rig.machine.respond("POST /tasks") { call in (201, TicketJSON.text(TicketJSON.wire(["id": call.json!["id"]!, "number": 15, "title": "New", "seq": 150]))) }
        let made = rig.store.addTask(title: "New", project: projectId, labels: ["agents"])
        await eventually("made") { rig.machine.count("POST /tasks") == 1 }
        let sent = rig.machine.last("POST /tasks")?.json
        #expect(sent?["projectId"] == .string(TicketJSON.project) && sent?["labels"] == [.string(TicketJSON.label)])
        // Found by the filters it was made with.
        let byLabel = BoardLogic.Filter(), mine = rig.store.board.tasks.first { $0.id == made.id }
        var f = byLabel
        f.labels = ["agents"]
        f.projects = [projectId]
        #expect(mine.map { BoardLogic.matches($0, board: rig.store.board, filter: f) } == true)
    }

    @Test func theFilterMenuCountsByLabelAndProjectOverTheMachinesTickets() async throws {
        let other = "0f8c1d1e-0000-4000-8000-000000000015"
        let rig = MachineBoardRig(tickets: [TicketJSON.wire(), TicketJSON.wire(["id": .string(other), "number": 15, "labels": [], "projectId": nil])])
        try await rig.live()
        let board = rig.store.board
        #expect(board.tasks.count == 2)
        var f = BoardLogic.Filter()
        f.labels = ["agents"]
        #expect(BoardLogic.filtered(board.tasks, board: board, filter: f).map(\.number) == [14])
        var p = BoardLogic.Filter()
        p.projects = [projectId]
        #expect(BoardLogic.filtered(board.tasks, board: board, filter: p).map(\.number) == [14])
        let counts = BoardFilterCategory.counts(filter: BoardLogic.Filter(), board: board)
        #expect(counts["label:agents"] == 1 && counts["project:\(projectId.uuidString)"] == 1)
        // A saved view keeps the tokens and finds the same.
        let saved = try JSONDecoder().decode(BoardLogic.Filter.self, from: JSONEncoder().encode(f))
        #expect(BoardLogic.filtered(board.tasks, board: board, filter: saved).count == 1)
    }

    @Test func archivingAProjectIsTheMachinesAndARefusalIsSaid() async throws {
        try await rig.live()
        rig.machine.answer("PATCH /planner/project/\(TicketJSON.project)", 409, #"{"error":"stale_seq","message":"Luna changed on the machine meanwhile.","current":null}"#)
        rig.store.editProject(projectId) { $0.archived = true }
        await eventually("asked") { rig.machine.count("PATCH /planner/project/\(TicketJSON.project)") == 1 }
        #expect(rig.machine.last("PATCH /planner/project/\(TicketJSON.project)")?.json?["archived"] == true)
        await eventually("said") { rig.store.refusal != nil }
        #expect(rig.store.refusal?.why.isEmpty == false)
    }

    @Test func aMachineWithoutFocusBlocksKeepsThisMacsAndAFailedReadIsAFailure() async throws {
        try await rig.live()
        #expect(!rig.domain.planner.keepsFocusBlocks, "the machine said there is no such kind: this Mac's copy stays")
        let failing = MachineBoardRig()
        failing.machine.fail("GET /planner/focus_block", .timedOut)
        await #expect(throws: (any Error).self) { try await failing.live() }
        #expect(!failing.domain.planner.keepsFocusBlocks)
    }

    /// What New task's project chip and the sidebar's Projects rows read is the board's projects, the machine's,
    /// less the archived: a project the machine archives leaves both, and its tickets stay found by their filter.
    @Test func theNewTaskPickerAndTheSidebarShowTheMachinesProjectsUntilItArchivesOne() async throws {
        try await rig.live()
        let shown = { rig.store.board.projects.filter { !$0.archived } }
        #expect(shown().map(\.name) == ["Luna"] && shown().first?.prefix == "LUNA" && shown().first?.id == projectId)
        let open = rig.store.board.tasks.filter { $0.projectId == projectId && !$0.isDone }
        #expect(open.count == 1, "the sidebar's line counts the machine's tickets of the project")
        #expect(BoardLogic.filtered(rig.store.board.tasks, board: rig.store.board, filter: BoardLogic.Filter(query: "", project: projectId)).count == 1)
        // The capture's @project resolves to the machine's project by name.
        let parsed = CaptureParser.parse("fix the lock @Luna", labels: rig.store.board.labels.map(\.name), projects: rig.store.board.projects.map(\.name))
        #expect(parsed.project == "Luna")
        rig.domain.heard(.entityUpdated(StreamEntity(kind: .project, id: TicketJSON.project, seq: 300, value: ["id": .string(TicketJSON.project), "seq": 300, "name": "Luna", "prefix": "LUNA", "hue": 2, "archived": true])))
        await eventually("archived") { shown().isEmpty }
        #expect(rig.task.projectId == projectId, "an archived project's tickets keep it")
    }
}
