import Foundation

/// What needs you, summed: the closed island's first rung, the header's
/// "N need you" and the Inbox tab's dot all read it
/// (docs/design/island/island-redesign.html, "Closed" and "Header").
///
/// It is the Inbox's queue counted (`InboxQueue.entries`): held approvals
/// and questions from `HookServer`'s one queue, every session's, a terminal's
/// too (the board's items that are a held request are the queue's own, so
/// none counts twice), a session asking in its terminal with nothing held
/// (`InboxDeck.terminalWaits`: a card that says to answer there), and
/// whatever the notch snoozed left out. The rest
/// is the board's Inbox (plans to approve, evidence, ships, a harness waiting,
/// a failed or stale run), the pull requests that ask for your review or have
/// a red check.
struct NeedsYou: Equatable, Sendable {
    var approvals = 0
    var questions = 0
    /// The board's items that are not a held request (`Inbox.Kind`).
    var board = 0
    /// Pull requests asking for your review.
    var reviews = 0
    /// Your pull requests with a failing check.
    var redChecks = 0
    /// Steps only you can do, agents' `needs_you` (Labs: Session tools).
    var steps = 0
    /// Working sessions gone quiet (`StallWatch`).
    var quiet = 0

    /// What sessions propose (`ProposalDesk`).
    var proposals = 0

    var count: Int { approvals + questions + board + reviews + redChecks + steps + quiet + proposals }

    /// Something blocks an agent: the only things the notch opens for unasked.
    var blocksAnAgent: Bool { approvals + questions > 0 }

    /// A red check lights the rung — never during focus, which keeps it in the count only.
    func lit(focusing: Bool) -> Bool {
        !focusing && redChecks > 0
    }

    /// The header's words: "3 need you", "1 needs you"; nil for none.
    var headerText: String? {
        count == 0 ? nil : "\(count) need\(count == 1 ? "s" : "") you"
    }
}

extension NeedsYou {
    /// What the Inbox's queue holds, counted: the header, the rung and the
    /// queue are one list, so they never disagree.
    init(entries: [InboxQueue.Entry]) {
        let kinds = entries.map(\.kind)
        self.init(approvals: kinds.filter { $0 == .approval }.count,
                  questions: kinds.filter { $0 == .question }.count,
                  board: kinds.filter { $0.group == 1 && $0 != .step && $0 != .quiet && $0 != .proposal }.count,
                  reviews: kinds.filter { $0 == .review }.count,
                  redChecks: kinds.filter { $0 == .checks }.count,
                  steps: kinds.filter { $0 == .step }.count,
                  quiet: kinds.filter { $0 == .quiet }.count,
                  proposals: kinds.filter { $0 == .proposal }.count)
    }
}
