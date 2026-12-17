import Foundation

/// The window's Inbox, which the Luna machine works out: one stream, narrowed by source chips. The ticket's own
/// (`TicketGateKeys`) are under it, and act in place. `A` asks first, by y.
enum InboxKeySurface: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable {
        case approveAll, ship, snooze, done, undo, open
        case up, down, first, last, previousChip, nextChip, chip, close
    }

    /// What is picked: nothing, what this Mac holds for you, or the machine's item.
    enum Row: Hashable, Sendable { case none, local, machine }

    struct Facts: Equatable, Sendable {
        var ticket = TicketKeyFacts()
        var row = Row.none
        var hasRows = false
        /// How many gates one yes answers.
        var together = 0
        /// The machine is out of reach: nothing can be changed.
        var offline: String?
        /// The last done is still there to take back.
        var canUndo = false

        func mark() -> KeyAvailability {
            switch row {
            case .none: .off("nothing is picked")
            case .local: .off("a held request is answered, not put off")
            case .machine: offline.map(KeyAvailability.off) ?? .on
            }
        }
    }

    static let scope = KeyScope.inbox
    private static let moves: @Sendable (Facts) -> KeyAvailability = { $0.hasRows ? .on : .off("nothing waits here") }

    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.approveAll, "A", "approve all", .gate, weight: 70, risk: .confirm, symbol: "checkmark.seal.fill") { f in
            f.offline.map(KeyAvailability.off) ?? (f.together > 0 ? .on : .off("nothing here is approved with others"))
        },
        .init(.ship, "S", "ship: approve it", .gate, weight: 60, risk: .destructive, symbol: "shippingbox") { f in
            f.ticket.state(["awaiting_ship"]) ? f.ticket.action("approve", or: "no gate is open") : .off("not at the ship gate")
        },
        .init(.snooze, "s", "snooze: 1 h, 3 h, tomorrow or Monday", .item, weight: 55, risk: .confirm, symbol: "moon.zzz", word: "snooze") { $0.mark() },
        .init(.done, "m / e", "done, until it is something else", .item, weight: 50, symbol: "checkmark", word: "done") { $0.mark() },
        .init(.undo, "u", "take back the last done", .item, weight: 45, symbol: "arrow.uturn.backward", word: "undo") { $0.canUndo ? .on : .off("nothing was just done") },
        .init(.open, "enter / o", "open it where it is acted on", .move, weight: 80, word: "open") { $0.row == .none ? .off("nothing is picked") : .on },
        .init(.up, "k / up", "previous item", .move, weight: 30, word: "up", when: moves),
        .init(.down, "j / down", "next item", .move, weight: 31, word: "down", when: moves),
        .init(.first, "gg", "first item", .move, weight: 8, word: "first", when: moves),
        .init(.last, "G", "last item", .move, weight: 8, word: "last", when: moves),
        .init(.previousChip, "h / left", "previous source", .move, weight: 28, word: "previous"),
        .init(.nextChip, "l / right", "next source", .move, weight: 29, word: "next"),
        .init(.chip, "1-6", "that source, as the chips stand", .move, weight: 10, word: "source"),
        .init(.close, "esc", "let go of it", .app, word: "let go"),
    ]
}

/// The machine's digest, in the Inbox.
enum DigestKeySurface: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable { case open, seen, up, down, close }

    struct Facts: Equatable, Sendable {
        var hasRows = false
        var picked = false
        var offline: String?
    }

    static let scope = KeyScope.digest
    private static let moves: @Sendable (Facts) -> KeyAvailability = { $0.hasRows ? .on : .off("nothing changed") }

    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.open, "o / enter", "open the ticket", .item, weight: 80, symbol: "arrow.up.forward", word: "open") { $0.picked ? .on : .off("no ticket selected") },
        .init(.seen, "m", "mark all seen", .item, weight: 70, symbol: "checkmark", word: "mark seen") { f in
            f.offline.map(KeyAvailability.off) ?? (f.hasRows ? .on : .off("nothing changed"))
        },
        .init(.up, "k / up", "previous ticket", .move, weight: 30, word: "up", when: moves),
        .init(.down, "j / down", "next ticket", .move, weight: 31, word: "down", when: moves),
        .init(.close, "esc / D", "back to the Inbox", .app, weight: 20, word: "back"),
    ]
}

/// An item as it was when it was asked about.
struct InboxTarget: KeyTarget {
    let key: String
    let name: String
    let rev: Int
    static let many = "items"
}
