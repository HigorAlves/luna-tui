import Foundation
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A machine's ticket on its card: its own words, and the one thing it asks.
struct MachineCardTests {
    private func facts(_ state: String, _ change: (inout BoardMachineFacts) -> Void = { _ in }) -> BoardMachineFacts {
        var m = BoardMachineFacts(ticketId: "t", state: state, words: "building")
        change(&m)
        return m
    }

    @Test func itsLineIsTheMachines() {
        let line = { (m: BoardMachineFacts) in BoardCardView.machineLine(m, isDone: false) }
        #expect(line(facts("implementing") { $0.running = true }) == "Building" && line(facts("implementing") { $0.queued = true }) == "Waits for a free slot")
        #expect(line(facts("awaiting_approval") { $0.waitingOnYou = true; $0.question = "Approve the plan?" }) == "Ready for your approval", "the study's word for a plan at its gate")
        #expect(line(facts("awaiting_ship") { $0.waitingOnYou = true; $0.question = "Ship this pull request?" }) == "Ship this pull request?")
        #expect(line(facts("escalated") { $0.waitingOnYou = true; $0.reason = "Two tests fail." }) == "Stopped · Two tests fail.")
        #expect(line(facts("implementing") { $0.running = true; $0.hold = "Paused: $8.40 of its $8.00" }) == "Paused: $8.40 of its $8.00")
        #expect(line(facts("in_session") { $0.session = .init(id: "s", agent: "Codex", status: "working", summary: nil) }) == "Codex · working")
        #expect(line(facts("draft")) == nil && BoardCardView.machineLine(facts("closed") { $0.running = true }, isDone: true) == nil)
    }
}
