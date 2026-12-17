import Foundation
import LunaMachine

/// Where the machine's board is read from and written to: the tickets domain
/// on the one connection (`MachineTicketsDomain`); a test's own.
@MainActor
protocol MachineTicketsSource: AnyObject {
    /// The machine's tickets, with the user's edits that are on their way on top.
    var tickets: [String: MachineTicket] { get }
    var notes: TicketNotes { get }
    var planner: PlannerBook { get }
    /// `settings/planner`.
    var plannerSettings: MachineSettingsArea? { get }
    /// Text a conflict keeps, by ticket.
    var conflicts: [String: [(id: String, changes: TicketEdit.Changes)]] { get }
    /// Tickets with an edit on its way.
    var pending: Set<String> { get }
    /// A machine is set up: the connection has a token for its address.
    var isSetUp: Bool { get }
    /// Why nothing can be sent now, in the machine's words; nil when it can.
    var refusal: String? { get }
    /// When it was last read; nil before the first read.
    var readAt: Date? { get }
    /// Why the board couldn't be read, while it is down; nil while it is live or reading.
    var failure: String? { get }
    /// Something of it is another.
    var onChange: (@MainActor () -> Void)? { get set }

    /// The machine's own version of a ticket, under the user's edits.
    func version(of ticket: String) -> Int?
    /// Sends an edit's fields, shown on the ticket until they are answered; the ticket's seq after it.
    /// What a 409 `stale_seq` stops is in `conflicts`.
    func send(_ request: TicketOutgoing.Request) async throws -> Int?
    /// Text typed over an edit that was stopped, kept with it.
    func keep(conflict: TicketEdit.Changes, on ticket: String)
    /// Sends a conflict's text again, or lets it go.
    func resend(conflict id: String, on ticket: String) async throws
    func dismiss(conflict id: String, on ticket: String)
    /// Asks the machine something of a ticket, and keeps the ticket it answers.
    @discardableResult func act(_ call: (MachineClient) async throws -> MachineTicket) async throws -> MachineTicket?
    /// Asks the machine something else; nil when Luna stopped or forgot meanwhile.
    func ask<T: Sendable>(_ call: (MachineClient) async throws -> T) async throws -> T?
    /// Keeps what an answer said.
    func keep(_ comment: TicketComment)
    func keep(_ subtask: TicketSubtask)
    func remove(subtask id: String)
    func remove(ticket id: String)
    func keep(_ settings: MachineSettingsArea)
    /// A planner entity an answer made or changed, as it came; `removed` by its id.
    func keep(_ kind: StreamEntity.Kind, _ item: WireValue)
    func remove(_ kind: StreamEntity.Kind, _ id: String)
}
