import Foundation
import LunaMachine
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Tickets and planner entities as the machine writes them, and a machine that serves them.
enum TicketJSON {
    static let id = UUID(uuidString: "0F8C1D1E-0000-4000-8000-000000000014")!
    static let project = "0f8c1d1e-0000-4000-8000-00000000000a"
    static let label = "0f8c1d1e-0000-4000-8000-0000000000b1"

    static func move(_ to: String, _ reason: String? = nil, confirm: String? = nil) -> WireValue {
        ["to": .string(to), "allowed": .bool(reason == nil), "reason": reason.map(WireValue.string) ?? .null, "confirm": confirm.map(WireValue.string) ?? .null]
    }

    static func action(_ id: String, _ reason: String? = nil, confirm: String? = nil) -> WireValue {
        ["id": .string(id), "allowed": .bool(reason == nil), "reason": reason.map(WireValue.string) ?? .null, "confirm": confirm.map(WireValue.string) ?? .null]
    }

    static let base: [String: WireValue] = [
        "id": .string(id.uuidString.lowercased()), "title": "Resume sessions", "description": "Use --resume.", "criteria": ["The row comes back"],
        "repo": "github.com/acme/app", "source": ["kind": "luna", "by": "person"], "route": "feature", "state": "draft", "column": "Intake", "number": 14,
        "waitingOnYou": false, "running": false, "queued": false, "seq": 100, "projectId": .string(project), "labels": [.string(label)], "dueAt": nil,
        "manualPriority": "high", "estimateMinutes": 45, "day": "2026-12-01", "dayOrder": 1, "startMinute": 540, "order": 2, "recurrenceId": nil, "eventRef": nil, "recipeId": nil,
        "actualSeconds": 0, "rolledCount": 0, "lastRoll": nil, "execution": "pipeline", "session": nil, "hold": nil, "gate": nil, "stages": [:],
        "actions": [action("start"), action("delete", confirm: "This deletes the ticket and its history."), action("approve", "No gate is open.")],
        "moves": [move("Intake", "The ticket is already in Intake."), move("Triage"), move("Plan", "A ticket starts in Triage. Move it there to start it."),
                  move("Build", "A ticket starts in Triage. Move it there to start it."), move("Done", "A ticket starts in Triage. Move it there to start it.")],
        "createdAt": "2026-12-01T10:00:00.000Z", "updatedAt": "2026-12-01T10:05:00.000Z",
    ]

    static func wire(_ changes: [String: WireValue] = [:]) -> WireValue { .object(base.merging(changes) { $1 }) }
    static func ticket(_ changes: [String: WireValue] = [:]) -> MachineTicket { try! wire(changes).decoded() }
    static func text(_ value: WireValue) -> String { String(decoding: try! JSONEncoder().encode(value), as: UTF8.self) }
}

/// A machine with tickets, its domain live on it, and a board on that.
@MainActor
struct MachineBoardRig {
    let machine = FakeMachine()
    let link: MachineLink
    let domain: MachineTicketsDomain
    let backing: MachineBacking
    let store: BoardStore
    let local = BoardMemoryFile(), cache = BoardMemoryFile()
    final class Seen { var opened: [UUID] = []; var focused: [(UUID, Int, String)] = [] }
    let seen = Seen()

    /// `gather` is zero unless a test is about it: every update is drawn as it is said.
    init(tickets: [WireValue] = [TicketJSON.wire()], cache: Data? = nil, gather: Duration = .zero, keepAfter: Duration = .seconds(10),
         gatherSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         keepSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        link = MachineLink(client: MachineClient(transport: machine, tokens: { _ in "t" }), isTestHost: false)
        domain = MachineTicketsDomain(link: link, gather: gather, sleep: gatherSleep)
        self.cache.write(cache)
        backing = MachineBacking(source: domain, local: local, cache: self.cache, pause: .milliseconds(5), keepAfter: keepAfter, sleep: keepSleep, open: { [seen] in seen.opened.append($0) },
                                 focused: { [seen] in seen.focused.append(($0, $1, $2)) })
        machine.answer("GET /tasks", 200, TicketJSON.text(.array(tickets)))
        machine.header("GET /tasks", "X-Luna-Seq", "100")
        let lists: [String: [WireValue]] = [
            "project": [["id": .string(TicketJSON.project), "seq": 4, "name": "Luna", "prefix": "LUNA", "hue": 2, "repo": "github.com/acme/app", "recipeId": nil, "archived": false, "budgetUsd": 20]],
            "label": [["id": .string(TicketJSON.label), "seq": 5, "name": "agents", "hue": 0, "excludedFromCapacity": false]],
            "day": [["id": "2026-11-30", "seq": 6, "plannedAt": "2026-11-30T09:00:00Z", "shutDownAt": nil]],
        ]
        for kind in PlannerBook.kinds.map(\.rawValue) + ["comment", "subtask", "board_order"] {
            machine.answer("GET /planner/\(kind)", 200, TicketJSON.text(["items": .array(lists[kind] ?? []), "seq": 100]))
        }
        machine.answer("GET /settings/planner", 200, #"{"area":"planner","rev":3,"enabled":true,"values":{"workdayMinutes":300,"timeZone":"\#(TimeZone.current.identifier)"}}"#)
        machine.answer("GET /settings/tickets", 200, #"{"area":"tickets","rev":2,"enabled":true,"values":{}}"#)
        store = BoardStore(backing: backing, folders: ProjectFolders(defaults: nil))
    }

    func live() async throws {
        domain.statusChanged(.live)
        try await domain.readAfterReady(nil)
    }

    func down(_ why: String = "The Luna machine isn't running at 127.0.0.1:4318.") { domain.statusChanged(.down(why)) }

    /// The machine's ticket changed by itself.
    func says(_ changes: [String: WireValue], seq: Int) {
        let data = TicketJSON.text(["type": "task.updated", "seq": .int(seq), "task": TicketJSON.wire(changes.merging(["seq": .int(seq)]) { $1 })])
        domain.heard(StreamMessage.read(ServerSentEvent(event: "task.updated", data: data)))
    }

    var task: BoardTask { store.task(TicketJSON.id)! }
    var path: String { "/tasks/\(TicketJSON.id.uuidString.lowercased())" }
}
