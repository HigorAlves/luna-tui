import Foundation

/// What a ticket dropped on a column does: the machine's legal move, what it asks first, or why not.
/// The machine's `moves` decide; nothing is worked out here. Pure.
public struct TicketDrop: Equatable, Sendable {
    public let request: TicketMoveRequest
    /// The sentence to show before it goes; nil when it needs no yes.
    public let confirm: String?
    /// The seq it is made on.
    public let seq: Int

    /// Why a drop does nothing, as a sentence for a person.
    public struct Refused: Error, Equatable, Sendable {
        public let reason: String
        public init(_ reason: String) { self.reason = reason }
    }

    /// What stands between a drop and its going: a yes to this sentence.
    public enum Ask: Equatable, Sendable {
        case confirm(String)
    }

    /// What it says before the drop, for a column to name; nil where it can't land.
    public static func line(_ ticket: MachineTicket, on column: MachineColumn) -> String? {
        guard let move = ticket.move(to: column), move.allowed else { return nil }
        return move.confirm
    }

    /// A drop of `ticket` on `column`.
    public static func of(_ ticket: MachineTicket, on column: MachineColumn) -> Result<TicketDrop, Refused> {
        guard column != .unknown, let move = ticket.move(to: column) else { return .failure(Refused("The Harness didn't say whether it may move there.")) }
        guard move.allowed else { return .failure(Refused(move.reason ?? "The Harness doesn't allow that move.")) }
        guard let seq = ticket.seq else { return .failure(Refused("The Harness didn't say how new this ticket is.")) }
        return .success(TicketDrop(request: TicketMoveRequest(to: column), confirm: move.confirm, seq: seq))
    }

    /// What it asks before it goes out.
    public var asks: Ask? { confirm.map(Ask.confirm) }

    /// The same, the user having said yes.
    public func confirmed() -> TicketDrop {
        var request = request
        request.confirm = true
        return TicketDrop(request: request, confirm: nil, seq: seq)
    }

    /// What a refusal asks, when an answer would carry it; nil: it is refused, in the error's words. A
    /// ticket that moved meanwhile isn't asked again: its own new moves are.
    public func asks(after error: MachineError) -> Ask? {
        switch error.refusal {
        // The other 428, a missing gate or number, is not one a person can answer.
        case .preconditionRequired where request.confirm != true && error.saysSentence: .confirm(error.message)
        default: nil
        }
    }
}

extension MachineError {
    /// The message is a sentence for a person, not about a field of the request.
    fileprivate var saysSentence: Bool { message.hasSuffix(".") && !message.contains("`") }
}

extension MachineColumn {
    /// Where a ticket is, in the machine's order.
    public var place: Int { Self.allCases.firstIndex(of: self) ?? Self.allCases.count }
}
