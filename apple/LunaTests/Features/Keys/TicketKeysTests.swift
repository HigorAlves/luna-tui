import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The machine board's and the ticket page's keys, as the plan's table has them.
struct TicketKeysTests {
    private static func ticket(_ state: String, _ allowed: Set<String> = [], hold: String? = nil) -> BoardMachineFacts {
        let ids = ["start", "approve", "request_changes", "reject", "answer", "hold", "release", "abort", "resume", "rewatch", "raise", "merge", "unmerge", "archive", "delete",
                   "remove_worktree", "take_session", "end_session", "handoff"]
        return BoardMachineFacts(ticketId: "t", state: state, words: state, hold: hold, actions: ids.map { .init(id: $0, allowed: allowed.contains($0), reason: allowed.contains($0) ? nil : "not now") })
    }

    static let states: [TicketKeyFacts] = ["draft", "awaiting_setup", "awaiting_answers", "awaiting_approval", "awaiting_test_check", "awaiting_design", "awaiting_ship", "reviewing_memory",
                                           "escalated", "paused_rate_limit", "implementing", "pr_watch", "in_session", "closed"].flatMap { state in
        [true, false].flatMap { onBoard in
            [["start", "approve", "request_changes", "reject", "answer", "abort", "resume", "rewatch", "archive", "delete", "remove_worktree", "end_session", "handoff", "raise", "merge"], ["hold"], ["release", "unmerge"], []].map { allowed in
                TicketKeyFacts(ticket: ticket(state, Set(allowed), hold: allowed.isEmpty ? nil : "Paused"), onBoard: onBoard, gaps: allowed.count, hasRecord: true, hasPR: onBoard, hasIssue: true, hasJira: onBoard, hasRepo: false, hasRun: true)
            }
        }
    } + [TicketKeyFacts(ticket: ticket("awaiting_setup", ["approve", "request_changes"]), asksDedup: true), TicketKeyFacts(), TicketKeyFacts(ticket: ticket("draft", ["start"]), offline: "The machine isn't running")]

    private static let pages = states.flatMap { f in
        ["overview", "evidence"].map { TicketPageKeys.Facts(ticket: { var f = f; f.onBoard = false; return f }(), section: $0, hasRows: true, hasReferences: true, engines: true, merged: f.hasJira, hasEvidence: true) }
    }
    private static let boards = states.map { f in BoardKeySurface.Facts(ticket: { var f = f; f.onBoard = true; return f }(), isEmpty: f.ticket == nil, needsYou: f.gaps) }

    @Test func everyActionIsBoundAndNoStrokeMeansTwoThings() {
        #expect(KeyAudit.problems(TicketGateKeys.self, facts: Self.states) == [])
        #expect(KeyAudit.problems(TicketPageKeys.self, facts: Self.pages) == [])
        #expect(KeyAudit.problems(BoardKeySurface.self, facts: Self.boards) == [])
        #expect(KeyAudit.problems(BoardViewKeys.self, facts: [.init(), .init(machine: true, slack: true, digest: true)]) == [])
    }

    private static func board(_ f: TicketKeyFacts) -> KeyTable {
        var f = f
        f.onBoard = true
        return KeyTable([BoardKeySurface.rows(.init(ticket: f, needsYou: 1), part: 0), TicketGateKeys.rows(f, part: 1), BoardViewKeys.rows(.init(machine: true, slack: true, digest: true), part: 2), KeyShell.rows(.init(), part: 3)])
    }

    private static func page(_ f: TicketKeyFacts, section: String = "overview") -> KeyTable {
        var f = f
        f.onBoard = false
        return KeyTable([TicketPageKeys.rows(.init(ticket: f, section: section, hasRows: true, hasReferences: true, engines: true, hasEvidence: true), part: 0), TicketGateKeys.rows(f, part: 1), KeyShell.rows(.init(), part: 2)])
    }

    private func label(_ table: KeyTable, _ key: Character) -> String? {
        switch table.resolve(KeyInput(KeyStroke(key))) {
        case .run(let row): row.label
        case .off(let row, _): "off: " + row.label
        case .none, .inert: nil
        }
    }

    /// Intake's duplicate question is answered, never approved; on the board it opens the ticket as any gate.
    @Test func aDuplicateQuestionIsAnsweredNotApproved() {
        var f = TicketKeyFacts(ticket: Self.ticket("awaiting_setup", ["approve", "request_changes"]), asksDedup: true)
        #expect(label(Self.page(f), "a") == "say whether it's a duplicate" && label(Self.board(f), "a") == "open to approve")
        f.asksDedup = false
        #expect(label(Self.page(f), "a") == "approve")
    }

    /// Nothing is done with a stage's engine once each has started.
    @Test func theEngineKeyIsOffWhenEveryStageStarted() {
        #expect(EnginesPage.canPick([]) == false)
    }

    /// The plan's table, every key of it, on the surface in front.
    @Test func thePlansKeysAreAllThere() {
        let gate = TicketKeyFacts(ticket: Self.ticket("awaiting_approval", ["approve", "request_changes", "reject", "archive", "delete"]), gaps: 2, hasRecord: true, hasRepo: false)
        let board = Self.board(gate), page = Self.page(gate)
        for key in "anerNuATXwZCdJRoOft12345678!@vVFIDPB$KMS/hjklG" { #expect(label(board, key) != nil, "board \(key)") }
        for pair in ["gg", "gs", "gr", "ga", "gt", "zc", "zo", "zz"] {
            #expect(board.resolve(KeyStroke(pair.first!), KeyInput(KeyStroke(pair.last!))) != .none, "\(pair)")
        }
        for key in "arNuATXwZCdRfSi123456789JKEMUe" { #expect(label(page, key) != nil, "ticket \(key)") }
        let asked = TicketKeyFacts(ticket: Self.ticket("awaiting_answers", ["answer"]))
        #expect(label(Self.board(asked), "p") == "post the questions at the source" && label(Self.page(asked), "p") == "post the questions at the source")
        for key in "yn" { #expect(label(Self.page(gate, section: "evidence"), key) != nil) }
        #expect(label(page, "y") == nil, "only in Evidence")
    }

    /// Scope beats view: S is Slack on the board, ship on the ticket; J is Jira there, a line here.
    @Test func aKeyIsItsSurfacesOwn() {
        let ship = TicketKeyFacts(ticket: Self.ticket("awaiting_ship", ["approve"]))
        #expect(label(Self.board(ship), "S") == "Slack" && label(Self.page(ship), "S") == "ship: approve it")
        #expect(label(Self.board(ship), "J") == "link a Jira issue" && label(Self.page(ship), "J") == "a line down")
        #expect(label(Self.board(ship), "a") == "open to approve" && label(Self.page(ship), "a") == "ship")
        #expect(label(Self.board(ship), "M") == "Compliance" && label(Self.page(ship), "M") == "off: close as a duplicate")
        #expect(label(Self.board(ship), "1") == "jump to that column" && label(Self.page(ship), "1") == "jump to that section")
    }

    /// What ends, sends outside or deletes is answered by y alone.
    @Test func whatDestroysIsAnsweredByYAlone() {
        let risky: Set<TicketGateKeys.Action> = [.ship, .reject, .abort, .worktree, .delete, .unlinkJira, .endSession]
        #expect(Set(TicketGateKeys.bindings.filter { $0.risk == .destructive }.map(\.action)) == risky)
        #expect(TicketPageKeys.bindings.filter { $0.risk == .destructive }.map(\.action) == [.ship])
        // M only opens the palette on the ticket to name: the command it opens is the one that ends it, by y alone.
        #expect(PaletteCommand.duplicateOf("x").risk == .destructive)
    }

    @Test func awayTheKeysSayWhy() {
        let away = TicketKeyFacts(ticket: Self.ticket("draft", ["start", "delete"]), offline: "The machine isn't running")
        for key in "ad" {
            guard case .off(_, let why) = Self.board(away).resolve(KeyInput(KeyStroke(key))) else { Issue.record("\(key) is on"); continue }
            #expect(why == "The machine isn't running")
        }
        #expect(label(Self.board(away), "j") == "next ticket", "reading still works")
    }

    @Test func theMachinesReasonIsTheKeysReason() {
        guard case .off(_, let why) = Self.board(TicketKeyFacts(ticket: Self.ticket("implementing"))).resolve(KeyInput(KeyStroke("X"))) else { Issue.record("on"); return }
        #expect(why == "not now")
    }

    @MainActor @Test func returnOpensTheTicketAndIsOffWithNoTicket() {
        let on = BoardKeySurface.Facts(ticket: TicketKeyFacts(ticket: BoardMachineFacts(ticketId: "t", state: "draft", words: "d"), onBoard: true))
        for (facts, wanted) in [(on, true), (BoardKeySurface.Facts(), false)] {
            let rows = KeySource([.surface(BoardKeySurface.self, facts: { facts }, run: { _, _ in })]).table.rows
            let open = rows.first { BoardKeySurface.action(of: $0.id) == .open }
            #expect(open?.isOn == wanted && open?.keycap == "↩")
        }
    }

    @MainActor @Test func escClosesTheTicketAndTheTicketsOwnKeysBackOut() {
        let rows = KeySource([.surface(TicketPageKeys.self, facts: { TicketPageKeys.Facts() }, run: { _, _ in })]).table.rows
        #expect(rows.contains { TicketPageKeys.action(of: $0.id) == .close && $0.keycap == "esc" && $0.isOn })
    }
}
