import Foundation
import Testing
@testable import LunaMachine

/// A drag on the machine's board: a legal move, or why not.
struct TicketDropTests {
    /// A draft in Intake: Triage starts it, Done cancels it after a yes; every other column is refused with the machine's reason.
    private let gated = TicketFixture.ticket([
        "seq": 90,
        "moves": [["to": "Done", "allowed": true, "reason": nil, "confirm": "This cancels the ticket: it is archived and stays in Done."],
                  ["to": "Build", "allowed": false, "reason": "Moves happen in Intake only. A stage is running.", "confirm": nil]],
    ])

    private func drop(_ ticket: MachineTicket, _ column: MachineColumn) throws -> TicketDrop { try TicketDrop.of(ticket, on: column).get() }

    @Test func aLegalMoveGoesOnTheSeqItWasMadeOn() throws {
        let drop = try drop(TicketFixture.ticket(), .triage)
        #expect(drop.request == TicketMoveRequest(to: .triage) && drop.seq == 4182 && drop.asks == nil)
    }

    @Test(arguments: [(MachineColumn.plan, "A ticket starts in Triage. Move it there to start it."), (.intake, "The ticket is already in Intake."),
                      (.done, "The Harness didn't say whether it may move there."), (.unknown, "The Harness didn't say whether it may move there.")])
    func anotherSaysWhyNotInTheMachinesWords(_ column: MachineColumn, _ why: String) {
        #expect(TicketDrop.of(TicketFixture.ticket(), on: column) == .failure(.init(why)))
    }

    @Test func aTicketWithNoSeqIsNotMoved() {
        #expect(throws: TicketDrop.Refused.self) { try drop(TicketFixture.ticket(["seq": nil]), .triage) }
    }

    @Test func aCancelAsksFirstAndGoesOnTheYes() throws {
        let drop = try drop(gated, .done)
        #expect(drop.asks == .confirm("This cancels the ticket: it is archived and stays in Done.") && drop.request.confirm == nil)
        let yes = drop.confirmed()
        #expect(yes.request.confirm == true && yes.asks == nil && yes.seq == 90)
        #expect(TicketDrop.line(gated, on: .done) == "This cancels the ticket: it is archived and stays in Done." && TicketDrop.line(gated, on: .build) == nil)
        #expect(TicketDrop.of(gated, on: .build) == .failure(.init("Moves happen in Intake only. A stage is running.")))
    }

    @Test func whatTheMachineStillAsksIsAskedAndTheRestRefused() throws {
        let drop = try drop(gated, .done)
        func said(_ status: Int, _ code: String, _ message: String) -> MachineError { .api(status: status, code: code, message: message) }
        #expect(drop.asks(after: said(400, "reason_required", "say why")) == nil, "no move takes a note")
        #expect(drop.asks(after: said(428, "precondition_required", "This cancels the ticket: it is archived and stays in Done.")) == .confirm("This cancels the ticket: it is archived and stays in Done."))
        #expect(drop.confirmed().asks(after: said(428, "precondition_required", "This cancels the ticket.")) == nil)
        #expect(drop.asks(after: said(428, "precondition_required", "this move decides a gate: send the gate's id as `gate`")) == nil)
        for code in ["stale_seq", "stale_gate", "illegal_move"] { #expect(drop.asks(after: said(409, code, "it moved")) == nil) }
        #expect(drop.asks(after: .noAnswer) == nil)
    }
}
