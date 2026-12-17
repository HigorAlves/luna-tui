import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// A ticket made from a Teams message goes to the machine through the board's one add path and
/// comes back in Intake, its project and labels as the machine says them.
@MainActor
struct MachineChatTicketsTests {
    private let rig = MachineBoardRig(tickets: [])
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let project = UUID(uuidString: TicketJSON.project)!

    /// The machine's answer to the create: the ticket it kept, in Intake, with the source it was sent.
    private func answer(_ made: BoardTask, source: WireValue) {
        rig.machine.answer("POST /tasks", 201, TicketJSON.text(TicketJSON.wire([
            "id": .string(made.id.uuidString.lowercased()), "title": .string(made.title), "number": 15, "seq": 140, "column": "Intake", "state": "draft",
            "source": source, "criteria": [],
        ])))
    }

    @Test func aTeamsPostBecomesAnIntakeTicketOnTheMachine() async throws {
        try await rig.live()
        let teams = TeamsInboxTests.make(wire: GraphWire(route: { _ in nil }))
        teams.preview(state: .connected, signedIn: true, items: TeamsStudy.items(now))
        let pane = InboxTeamsPane(teams: teams)
        #expect(pane.makeTicket(TeamsStudy.postId, store: rig.store))
        var draft = try #require(pane.ticketDraft)
        draft.project = project
        rig.machine.hold("POST /tasks")
        let made = try #require(pane.created(draft, store: rig.store))
        #expect(made.columnId == BoardStage.intake.rawValue && made.source == .teams)
        let ref = InboxTeams.ref(TeamsStudy.postId)
        #expect(made.externalRef == ref)
        answer(made, source: ["kind": "notch", "ref": .string(ref), "id": .string(made.id.uuidString.lowercased())])
        rig.machine.release("POST /tasks")
        await eventually("made") { rig.store.task(made.id)?.number == 15 && rig.store.task(made.id)?.machine?.isPending == false }
        // Sent as what it stands for, so another Mac reads it back and finds it.
        #expect(rig.machine.last("POST /tasks")?.json?["source"] == ["kind": "notch", "ref": .string(ref), "id": .string(made.id.uuidString.lowercased())])
        #expect(rig.store.task(made.id)?.externalRef == ref && rig.store.task(made.id)?.source == .teams)
        #expect(rig.machine.count("POST /tasks") == 1 && rig.machine.last("POST /tasks")?.json?["projectId"] == .string(TicketJSON.project))
        #expect(rig.store.task(made.id)?.columnId == BoardStage.intake.rawValue && rig.store.task(made.id)?.projectId == project)
    }

    /// Another Mac, which never made it: the machine's ticket says what it stands for, so the item has its ticket and
    /// Make a ticket is not offered twice.
    @Test func anotherMacFindsTheTicketByWhatItStandsFor() async throws {
        let ref = InboxTeams.ref(TeamsStudy.postId)
        let other = MachineBoardRig(tickets: [TicketJSON.wire(["source": ["kind": "notch", "ref": .string(ref), "id": .string(TicketJSON.id.uuidString.lowercased())]])])
        try await other.live()
        let found = try #require(InboxChat.ticket(ref: ref, in: other.store.board))
        #expect(found.id == TicketJSON.id && found.source == .teams && found.externalRef == ref)
        #expect(InboxChat.ticket(ref: InboxTeams.ref("another post"), in: other.store.board) == nil)
        let teams = TeamsInboxTests.make(wire: GraphWire(route: { _ in nil }))
        teams.preview(state: .connected, signedIn: true, items: TeamsStudy.items(now))
        #expect(!InboxTeamsPane(teams: teams).makeTicket(TeamsStudy.postId, store: other.store), "its ticket is on the board: not offered again")
    }
}
