import Foundation

/// What a ticket's keys read of it, as the machine says it.
struct TicketKeyFacts: Equatable, Sendable {
    /// Nil: no ticket is picked.
    var ticket: BoardMachineFacts?
    /// Why nothing can be sent now; nil when it can.
    var offline: String?
    /// A gate answered from the board opens the ticket first; its page and the Inbox answer it.
    var onBoard = false
    /// Its gate is Intake's: whether it is a duplicate, and of which.
    var asksDedup = false
    /// Criteria of the plan's gate no scenario names.
    var gaps = 0
    var hasRecord = false
    var hasPR = false
    var hasIssue = false
    var hasJira = false
    var hasRepo = true
    /// A session of this Mac runs it, or a stage has a log.
    var hasRun = false
    /// A session of this Mac may work it, and why not.
    var blockedHere: String?
    /// How many tickets are marked: X, d, w and a act on them.
    var marked = 0

    /// An action of the machine's, as a key: on, or off with its reason.
    func action(_ id: String, or missing: String) -> KeyAvailability {
        guard let ticket else { return .off("no ticket selected") }
        if let offline { return .off(offline) }
        guard let action = ticket.action(id) else { return .off(missing) }
        return action.allowed ? .on : .off(action.reason ?? missing)
    }

    /// The same, shown only for a ticket in one of these states.
    func at(_ states: Set<String>, _ id: String, or missing: String) -> KeyAvailability {
        guard let ticket, states.contains(ticket.state) else { return .hidden }
        return action(id, or: missing)
    }

    func state(_ states: Set<String>) -> Bool { ticket.map { states.contains($0.state) } ?? false }

    /// Off without a ticket, or while the machine is away.
    func needs(_ ok: Bool = true, or why: String = "") -> KeyAvailability {
        guard ticket != nil else { return .off("no ticket selected") }
        if let offline { return .off(offline) }
        return ok ? .on : .off(why)
    }
}

/// A ticket's gate and what can be done to it: the same keys on the board, its page and the Inbox.
enum TicketGateKeys: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable {
        case start, openGate, answer, dedup, approve, ship, retry, resume
        case sendBack, rewatch, reject, excuse, openExcuse, skipRules, record, postQuestions, hold, letGo
        case abort, worktree, archive, escalation, delete, jira, unlinkJira, repo, pull, run
        case startHere, endSession, handOff, raise
    }

    static let scope = KeyScope.ticket
    private static let gates: Set<String> = ["awaiting_setup", "awaiting_approval", "awaiting_test_check", "awaiting_design", "awaiting_ship", "reviewing_memory"]

    static let bindings: [KeyBinding<Action, TicketKeyFacts>] = [
        .init(.start, "a", "start", .gate, weight: 90, command: "start", symbol: "play") { f in
            f.ticket == nil ? .off("no ticket selected") : f.at(["draft"], "start", or: "it can't be started")
        },
        .init(.openGate, "a", "open to approve", .gate, weight: 90, symbol: "arrow.up.forward") { f in
            f.onBoard && f.state(gates) ? f.needs() : .hidden
        },
        .init(.answer, "a", "answer the questions", .gate, weight: 90, symbol: "text.bubble") { $0.at(["awaiting_answers"], "answer", or: "no open questions") },
        .init(.approve, "a", "approve", .gate, weight: 90, risk: .confirm, symbol: "checkmark.seal") { f in
            f.onBoard || f.asksDedup ? .hidden : f.at(gates.subtracting(["awaiting_ship"]), "approve", or: "no gate is open")
        },
        .init(.dedup, "a", "say whether it's a duplicate", .gate, weight: 90, risk: .confirm, symbol: "doc.on.doc") { f in
            f.onBoard || !f.asksDedup ? .hidden : f.needs()
        },
        .init(.ship, "a", "ship", .gate, weight: 90, risk: .destructive, symbol: "shippingbox") { f in
            f.onBoard ? .hidden : f.at(["awaiting_ship"], "approve", or: "not at the ship gate")
        },
        .init(.retry, "a", "retry, with guidance", .gate, weight: 90, risk: .confirm, symbol: "arrow.clockwise") { $0.at(["escalated"], "approve", or: "no gate is open") },
        .init(.resume, "a", "resume after the usage limit", .gate, weight: 90, symbol: "playpause") { $0.at(["paused_rate_limit"], "resume", or: "not paused") },
        .init(.sendBack, "r", "send back, with a note", .gate, weight: 85, risk: .confirm, symbol: "arrow.uturn.backward") { f in
            f.state(["pr_watch"]) ? .hidden : f.action("request_changes", or: "nothing to send back")
        },
        .init(.rewatch, "r", "look at the pull request again", .gate, weight: 85, symbol: "arrow.clockwise") { $0.at(["pr_watch"], "rewatch", or: "not watching") },
        .init(.reject, "N", "reject, with a comment", .gate, weight: 80, risk: .destructive, symbol: "xmark.seal") { $0.action("reject", or: "only a plan or a release is rejected") },
        .init(.excuse, "u", "approve, excusing criteria", .gate, weight: 75, risk: .confirm, symbol: "checklist.unchecked") { f in
            guard !f.onBoard else { return .hidden }
            return f.needs(f.state(["awaiting_approval"]) && f.gaps > 0, or: f.state(["awaiting_approval"]) ? "every criterion has a scenario" : "not at the plan's gate")
        },
        .init(.openExcuse, "u", "open to excuse criteria", .gate, weight: 75, symbol: "checklist.unchecked") { f in
            guard f.onBoard else { return .hidden }
            return f.needs(f.state(["awaiting_approval"]), or: "not at the plan's gate")
        },
        .init(.skipRules, "A", "approve, skip the rules", .gate, weight: 40, risk: .confirm, symbol: "brain") { $0.needs($0.state(["reviewing_memory"]), or: "no memory review waiting") },
        .init(.record, "T", "correct the triage record", .gate, weight: 45, risk: .confirm, symbol: "pencil.line") { f in
            f.needs(f.hasRecord && f.state(["awaiting_answers", "awaiting_approval"]), or: f.hasRecord ? "corrected at the questions or the plan" : "triage wrote no record yet")
        },
        .init(.postQuestions, "p", "post the questions at the source", .gate, weight: 45, risk: .confirm, symbol: "paperplane") { $0.at(["awaiting_answers"], "answer", or: "no open questions") },
        .init(.hold, "x H", "hold: the Harness waits for you", .gate, symbol: "pause") { $0.action("hold", or: "the Harness doesn't answer it") == .on ? .on : .hidden },
        .init(.letGo, "x H", "let the Harness answer it", .gate, symbol: "play") { $0.action("release", or: "not on hold") == .on ? .on : .hidden },

        .init(.abort, "X", "abort the running stage", .item, weight: 45, risk: .destructive, symbol: "stop.circle") { $0.action("abort", or: "nothing is running") },
        .init(.worktree, "w", "remove its worktree", .item, weight: 40, risk: .destructive, symbol: "folder.badge.minus") { $0.action("remove_worktree", or: "no worktree yet") },
        .init(.archive, "Z", "archive, with a reason", .item, weight: 43, risk: .confirm, symbol: "archivebox") { $0.action("archive", or: "it has ended") },
        .init(.escalation, "C", "correct the escalation reason", .item, weight: 44, risk: .confirm, symbol: "exclamationmark.bubble") { $0.needs($0.state(["escalated"]), or: "not escalated") },
        .init(.delete, "d", "delete", .item, weight: 42, risk: .destructive, symbol: "trash") { $0.action("delete", or: "it can't be deleted") },
        .init(.jira, "J", "link a Jira issue", .item, weight: 50, command: "jira", risk: .confirm, symbol: "link") { $0.hasJira ? .hidden : $0.needs() },
        .init(.unlinkJira, "J", "unlink the Jira issue", .item, weight: 50, risk: .destructive, symbol: "personalhotspot.slash") { $0.hasJira ? $0.needs() : .hidden },
        .init(.repo, "R", "set the repository", .item, weight: 78, command: "repo", risk: .confirm, symbol: "shippingbox.circle") { $0.needs(!$0.hasRepo, or: "has a repository; :repo replaces it") },
        .init(.pull, "O", "open the pull request", .item, weight: 46, symbol: "arrow.triangle.pull") { f in
            f.ticket == nil ? .off("no ticket selected") : f.hasPR ? .on : .off("no pull request yet")
        },
        .init(.run, "f", "open the session or the log", .item, weight: 41, symbol: "terminal") { f in
            f.ticket == nil ? .off("no ticket selected") : f.hasRun ? .on : .off("nothing ran yet")
        },
        .init(.startHere, "x s", "start on this Mac", .item, symbol: "laptopcomputer") { f in
            guard f.ticket != nil, f.offline == nil, f.state(["draft"]) else { return .hidden }
            return f.blockedHere.map { .off($0) } ?? .on
        },
        .init(.endSession, "x e", "end the session's hold", .item, risk: .destructive, symbol: "person.badge.minus") { $0.state(["in_session"]) ? $0.action("end_session", or: "no session holds it") : .hidden },
        .init(.handOff, "x h", "hand it to the Harness", .item, risk: .confirm, symbol: "arrow.right.circle") { $0.state(["in_session"]) ? $0.action("handoff", or: "no session holds it") : .hidden },
        .init(.raise, "x b", "raise the budget", .item, risk: .confirm, symbol: "dollarsign.circle") { $0.ticket?.hold == nil ? .hidden : $0.action("raise", or: "no budget holds it") },
    ]
}

/// The ticket's page: its sections, and the keys only it has.
enum TicketPageKeys: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable {
        case section, nextSection, previousSection, references, fold, down, up, lineDown, lineUp, first, last, halfDown, halfUp, open
        case ship, edit, issue, engine, duplicate, undoDuplicate, useful, notUseful, comment, close
    }

    struct Facts: Equatable, Sendable {
        var ticket = TicketKeyFacts()
        var section: String = "overview"
        var sections = 1
        var hasRows = false
        var hasReferences = false
        /// tab is on one: ↩ opens it.
        var onReference = false
        var canEdit = true
        var engines = false
        var merged = false
        var hasEvidence = false
    }

    static let scope = KeyScope.ticket
    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.section, "1-9", "jump to that section", .move, weight: 30, word: "section"),
        .init(.nextSection, "l / right", "next section", .move, weight: 31, word: "next"),
        .init(.previousSection, "h / left", "previous section", .move, weight: 31, word: "previous"),
        .init(.down, "j / down", "next row", .move, weight: 25, word: "down"),
        .init(.up, "k / up", "previous row", .move, weight: 25, word: "up"),
        .init(.lineDown, "J", "a line down", .move, word: "line down"),
        .init(.lineUp, "K", "a line up", .move, word: "line up"),
        .init(.first, "gg", "the top", .move, word: "top"),
        .init(.last, "G", "the end", .move, word: "end"),
        .init(.halfDown, "ctrl+d", "half a page down", .move, word: "half down"),
        .init(.halfUp, "ctrl+u", "half a page up", .move, word: "half up"),
        .init(.references, "tab", "the next reference", .move, weight: 20, word: "references") { $0.hasReferences ? .on : .off("no references here") },
        .init(.fold, "space", "fold or unfold it", .move, weight: 20, word: "fold") { $0.hasReferences ? .on : .off("nothing folds here") },
        .init(.open, "enter", "open the row", .move, weight: 35, word: "open") { $0.hasRows || $0.onReference ? .on : .off("no rows here") },
        .init(.ship, "S", "ship: approve it", .gate, weight: 89, risk: .destructive, symbol: "shippingbox") { $0.ticket.at(["awaiting_ship"], "approve", or: "not at the ship gate") == .hidden ? .off("not at the ship gate") : $0.ticket.action("approve", or: "not at the ship gate") },
        .init(.edit, "e", "edit the ticket", .item, weight: 60, symbol: "pencil") { $0.ticket.needs($0.canEdit, or: "it can't be edited now") },
        .init(.comment, "c", "comment", .item, weight: 55, symbol: "text.bubble") { $0.ticket.needs() },
        .init(.issue, "i", "open the linked issue", .item, weight: 46, symbol: "arrow.up.right.square") { f in
            f.ticket.ticket == nil ? .off("no ticket selected") : f.ticket.hasIssue ? .on : .off("no issue linked")
        },
        .init(.engine, "E", "pick the stage's engine", .item, weight: 38, risk: .confirm, symbol: "cpu") { $0.ticket.needs($0.engines, or: "the engines weren't read yet") },
        .init(.duplicate, "M", "close as a duplicate", .item, weight: 37, command: "dup", symbol: "doc.on.doc") { $0.ticket.action("merge", or: "it has reached Build") },
        .init(.undoDuplicate, "U", "bring the duplicate back", .item, weight: 36, command: "undup", risk: .confirm, symbol: "arrow.uturn.left") { $0.merged ? $0.ticket.action("unmerge", or: "it wasn't merged") : .off("it wasn't merged") },
        .init(.useful, "y", "the evidence was useful", .item, weight: 65, symbol: "hand.thumbsup") { $0.section == "evidence" ? $0.ticket.needs($0.hasEvidence, or: "no evidence yet") : .hidden },
        .init(.notUseful, "n", "the evidence wasn't useful", .item, weight: 65, risk: .confirm, symbol: "hand.thumbsdown") { $0.section == "evidence" ? $0.ticket.needs($0.hasEvidence, or: "no evidence yet") : .hidden },
        .init(.close, "esc", "back to the board", .app, weight: 10, word: "back"),
    ]
}
