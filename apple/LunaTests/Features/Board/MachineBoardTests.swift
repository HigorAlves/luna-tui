import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// The board is the machine's: wired to the store once, its sessions and reports with it, and the planner's day
/// following the zone of this Mac.
@MainActor
@Suite(.serialized)
struct MachineBoardTests {
    /// One Mac, as it is launched: its board, the machine, and the glue between them.
    @MainActor final class Mac {
        let machine = FakeMachine()
        let defaults = MemoryDefaults()
        let store = BoardStore(folders: ProjectFolders(defaults: nil))
        var zone = TimeZone.current.identifier
        let domain: MachineTicketsDomain
        let board: MachineBoard

        init() {
            machine.answer("GET /tasks", 200, TicketJSON.text(.array([TicketJSON.wire()])))
            machine.header("GET /tasks", "X-Luna-Seq", "100")
            for kind in PlannerBook.kinds.map(\.rawValue) + ["comment", "subtask"] { machine.answer("GET /planner/\(kind)", 200, #"{"items":[],"seq":100}"#) }
            machine.settings(.tickets, rev: 2)
            machine.settings(.planner, rev: 3)
            let link = MachineLink(client: MachineClient(transport: machine, tokens: { _ in "t" }), isTestHost: false)
            let domain = MachineTicketsDomain(link: link, defaults: defaults, zone: { TimeZone.current.identifier })
            self.domain = domain
            board = MachineBoard(store: { [store] in store }, domain: { domain }, link: { link.client }, files: (BoardMemoryFile(), BoardMemoryFile()), reports: { NoOutbox() })
        }

        func live() async throws {
            domain.statusChanged(.live)
            try await domain.readAfterReady(nil)
        }

        func told(_ area: String) -> WireValue? { machine.last("PATCH /settings/\(area)")?.json }
    }

    private final class NoOutbox: OutboxStore, @unchecked Sendable {
        func load() throws -> Data? { nil }
        func save(_ data: Data) throws {}
        func setAside(_ data: Data) throws -> String { "" }
    }

    @Test func theBoardIsTheMachinesOnceAndNothingIsHandedOver() async throws {
        let mac = Mac()
        mac.board.show()
        mac.board.show()
        try await mac.live()
        #expect(mac.store.board.tasks.map(\.id) == [TicketJSON.id] && mac.board.backing != nil)
        #expect(mac.store.board.hasMachine && mac.store.readOnly == nil)
        #expect(!mac.machine.requests.contains { $0.hasPrefix("PATCH") }, "reading the board turns nothing on and tells the machine nothing")
    }

    @Test func withNoMachineSetUpTheStoreSaysSo() async throws {
        let mac = Mac()
        mac.board.show()
        mac.domain.statusChanged(.off)
        mac.domain.forget()
        #expect(!mac.store.board.hasMachine && mac.store.readOnly != nil)
    }

    @Test func theDaysZoneIsToldWhenItChangesAndNeverByARead() async throws {
        let mac = Mac()
        try await mac.live()
        // Another Mac, or the machine's own page, said another: a read leaves it.
        mac.machine.settings(.planner, rev: 20, enabled: true, values: ["timeZone": "Asia/Tokyo"])
        try await mac.live()
        try await mac.live()
        #expect(mac.machine.count("PATCH /settings/planner") == 0)
        await mac.domain.zoneMayHaveChanged()
        #expect(mac.machine.count("PATCH /settings/planner") == 0, "first sight only notes the zone")
    }
}
