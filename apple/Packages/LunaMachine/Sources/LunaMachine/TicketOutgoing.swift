import Foundation

/// A person's edits of tickets on their way: what they type is gathered for a moment, goes out one
/// request a ticket at a time, and each field on the `seq` it was typed over. So an edit never conflicts
/// with the one before it, and always does with someone else's of the same field. Pure; in memory only,
/// and nothing is kept for when the machine is back: what can't go is refused before it gets here.
public struct TicketOutgoing: Sendable {
    public typealias Changes = TicketEdit.Changes

    /// A request to send: one ticket's fields, all on one seq.
    public struct Request: Equatable, Sendable {
        public let ticket: String
        public let changes: Changes
        public let seq: Int
        /// The session whose tool makes it; nil for a person's.
        public let session: String?
        public init(ticket: String, changes: Changes, seq: Int, session: String? = nil) { (self.ticket, self.changes, self.seq, self.session) = (ticket, changes, seq, session) }
    }

    private struct Field: Sendable { var value: WireValue; var seq: Int }
    private struct Ticket: Sendable {
        var unsent: [String: Field] = [:]
        var sent: Changes? = nil
    }

    private var tickets: [String: Ticket] = [:]

    public init() {}

    public var isEmpty: Bool { tickets.isEmpty }
    /// The tickets with something to send and nothing out.
    public var ready: [String] { tickets.filter { !$0.value.unsent.isEmpty && $0.value.sent == nil }.keys.sorted() }

    /// What was typed and isn't out yet: drawn on top of everything else.
    public func unsent(_ ticket: String) -> Changes { tickets[ticket]?.unsent.mapValues(\.value) ?? [:] }

    /// An edit, over the ticket at `seq`.
    public mutating func edit(_ ticket: String, _ changes: Changes, over seq: Int) {
        for (field, value) in changes {
            let typedOver = tickets[ticket]?.unsent[field]?.seq ?? seq
            tickets[ticket, default: Ticket()].unsent[field] = Field(value: value, seq: typedOver)
        }
    }

    /// The next request of a ticket: the fields typed over the oldest seq. Nil while one is out.
    public mutating func next(_ ticket: String) -> Request? {
        guard var held = tickets[ticket], held.sent == nil, let seq = held.unsent.values.map(\.seq).min() else { return nil }
        let fields = held.unsent.filter { $0.value.seq == seq }
        let changes = fields.mapValues(\.value)
        for field in fields.keys { held.unsent[field] = nil }
        held.sent = changes
        tickets[ticket] = held
        return Request(ticket: ticket, changes: changes, seq: seq)
    }

    /// The request was taken, the ticket now at `seq`: what was typed over it meanwhile is on that.
    public mutating func taken(_ ticket: String, seq: Int?) {
        guard var held = tickets[ticket] else { return }
        if let seq { for field in held.sent?.keys ?? [:].keys { held.unsent[field]?.seq = seq } }
        held.sent = nil
        tickets[ticket] = held.unsent.isEmpty ? nil : held
    }

    /// The request was refused or got no answer: what was typed over it goes with it, to its own ending.
    public mutating func refused(_ ticket: String) -> Changes {
        guard var held = tickets[ticket] else { return [:] }
        let fields = held.sent?.keys.map { $0 } ?? []
        var typed: Changes = [:]
        for field in fields { typed[field] = held.unsent.removeValue(forKey: field)?.value }
        held.sent = nil
        tickets[ticket] = held.unsent.isEmpty ? nil : held
        return typed
    }

    /// The ticket is gone, or everything is.
    public mutating func forget(_ ticket: String) { tickets[ticket] = nil }
    public mutating func forget() { tickets = [:] }
}
