import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The window's Inbox on the registry: its own keys, the ticket's, the views'.
struct InboxMachineKeysTests {
    private static func ticket(_ state: String, _ actions: [BoardMachineFacts.Action] = []) -> TicketKeyFacts {
        TicketKeyFacts(ticket: BoardMachineFacts(ticketId: "t", state: state, words: state, actions: actions))
    }
    private static let yes = BoardMachineFacts.Action(id: "approve", allowed: true)
    private static let facts: [InboxKeySurface.Facts] = {
        var out: [InboxKeySurface.Facts] = []
        for row in [InboxKeySurface.Row.none, .local, .machine] {
            for offline in [nil, "the machine is away"] as [String?] {
                for (state, together) in [("awaiting_ship", 2), ("awaiting_approval", 0), ("draft", 1)] {
                    var t = ticket(state, [yes])
                    t.offline = offline
                    out.append(.init(ticket: t, row: row, hasRows: row != .none, together: together, offline: offline))
                }
            }
        }
        return out
    }()

    @Test func theyHold() {
        #expect(KeyAudit.problems(InboxKeySurface.self, facts: Self.facts) == [])
        #expect(KeyAudit.problems(DigestKeySurface.self, facts: [false, true].flatMap { a in [nil, "away"].map { DigestKeySurface.Facts(hasRows: a, picked: a, offline: $0) } }) == [])
        for f in Self.facts {
            #expect(KeyAudit.problems(composed: [InboxKeySurface.rows(f, part: 0), TicketGateKeys.rows(f.ticket, part: 1), BoardViewKeys.rows(.init(), part: 2)]) == [])
        }
    }

    /// The plan's "Inbox" row: the ticket's gate keys, A, 1–5, h and l.
    @Test func theyAreThePlans() {
        let keys = Set(InboxKeySurface.bindings.flatMap(\.sequences))
        for wanted in ["A", "h", "l", "1", "5", "S"] { #expect(KeySequence.parse(wanted)!.allSatisfy(keys.contains), "\(wanted)") }
        #expect(Set(DigestKeySurface.bindings.flatMap(\.sequences)).isSuperset(of: KeySequence.parse("o")!))
    }

    private func table(_ f: InboxKeySurface.Facts) -> KeyTable { KeyTable([InboxKeySurface.rows(f, part: 0), TicketGateKeys.rows(f.ticket, part: 1), BoardViewKeys.rows(.init(), part: 2)]) }
    private func label(_ f: InboxKeySurface.Facts, _ key: KeyStroke) -> String? { if case .run(let row) = table(f).resolve(KeyInput(key)) { row.label } else { nil } }
    private func why(_ f: InboxKeySurface.Facts, _ key: KeyStroke) -> String? { if case .off(_, let why) = table(f).resolve(KeyInput(key)) { why } else { nil } }

    @Test func aIsTheTicketsAndAIsAllOfThem() {
        let f = InboxKeySurface.Facts(ticket: Self.ticket("awaiting_approval", [Self.yes]), row: .machine, hasRows: true, together: 3)
        #expect(label(f, KeyStroke("a")) == "approve" && label(f, KeyStroke("A")) == "approve all")
        #expect(InboxKeySurface.bindings.first { $0.action == .approveAll }?.risk != KeyRisk.none)
        #expect(why(.init(row: .machine, hasRows: true, together: 0), KeyStroke("A")) == "nothing here is approved with others")
        #expect(why(.init(row: .machine, hasRows: true, together: 2, offline: "away"), KeyStroke("A")) == "away")
    }

    @Test func SShipsAndSlackIsItsTab() {
        let ship = InboxKeySurface.Facts(ticket: Self.ticket("awaiting_ship", [Self.yes]), row: .machine, hasRows: true)
        #expect(label(ship, KeyStroke("S")) == "ship: approve it")
        #expect(why(.init(ticket: Self.ticket("draft"), row: .machine, hasRows: true), KeyStroke("S")) == "not at the ship gate")
    }

    @Test func anActionThatIsOffSaysTheMachinesReason() {
        let f = InboxKeySurface.Facts(ticket: Self.ticket("awaiting_approval", [.init(id: "approve", allowed: false, reason: "Two people approve this one.")]), row: .machine, hasRows: true)
        #expect(why(f, KeyStroke("a")) == "Two people approve this one.")
    }

    @Test func marksAreTheMachinesItemsAlone() {
        #expect(label(.init(row: .machine, hasRows: true), KeyStroke("s"))?.hasPrefix("snooze") == true && label(.init(row: .machine, hasRows: true), KeyStroke("m"))?.hasPrefix("done") == true)
        #expect(why(.init(row: .local, hasRows: true), KeyStroke("s")) == "a held request is answered, not put off")
        #expect(why(.init(row: .machine, hasRows: true, offline: "away"), KeyStroke("m")) == "away")
        #expect(label(.init(row: .machine, hasRows: true, offline: "away"), KeyStroke("j")) == "next item", "what was read is still walked")
    }
}
