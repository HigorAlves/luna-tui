import Foundation
import LunaMachine
import Testing
@testable import Luna

/// A reconnect: the tasks are listed, the stream opens after the list and replays what changed since.
@MainActor
struct MachineStreamReplayTests {
    private let rig = MachineBoardRig()
    private var id: String { TicketJSON.id.uuidString.lowercased() }

    /// DISCOVER-290 stayed on Verify while the machine had it in Build: the stream's word was adopted over by the older list.
    @Test func aListReadBeforeTheStreamDoesNotUndoWhatTheStreamSaysAfterIt() async throws {
        try await rig.live()
        rig.machine.answer("GET /tasks", 200, TicketJSON.text(.array([TicketJSON.wire(["state": "verifying", "column": "Verify", "seq": 4690])])))
        rig.domain.streamOpening()
        let listed = try await rig.link.client.tasks()
        rig.says(["state": "implementing", "column": "Build", "seq": 4700], seq: 4700)
        try await rig.domain.readAfterReady(listed)
        #expect(rig.domain.tickets[id]?.state == "implementing" && rig.task.columnId == BoardStage.build.rawValue)
    }

    @Test func aTicketTheListHasNewerOrTheStreamNeverSaidStillTakesTheLists() async throws {
        try await rig.live()
        rig.machine.answer("GET /tasks", 200, TicketJSON.text(.array([TicketJSON.wire(["title": "From the list", "seq": 4690])])))
        rig.domain.streamOpening()
        let listed = try await rig.link.client.tasks()
        try await rig.domain.readAfterReady(listed)
        #expect(rig.domain.tickets[id]?.title == "From the list")
    }
}
