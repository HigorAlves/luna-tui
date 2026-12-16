import Foundation

/// What on this Mac asks you for a ticket of the machine's board: a held question or approval of a session of this Mac,
/// a harness that waits on you; and the counts the band's badge and the notch's Up next read. The machine's own gates
/// are `InboxMachine`'s. Pure: the board and what Luna knows of its runs go in (`Facts`), the items and words come out.
enum Inbox {
    /// What an item asks of you.
    enum Kind: String, CaseIterable, Sendable {
        /// A held question.
        case question
        /// A held approval (a tool call).
        case approval
        /// A harness that says it waits on you, or is blocked.
        case waiting

        var split: Split { .answer }

        /// An SF Symbol.
        var symbol: String {
            switch self {
            case .question: "questionmark.circle"
            case .approval, .waiting: "hand.raised"
            }
        }
    }

    /// The board's own tabs, in the study's order.
    enum Split: String, CaseIterable, Sendable {
        case approve, answer

        var label: String {
            switch self {
            case .approve: "Approve"
            case .answer: "Answer"
            }
        }
    }

    /// What Luna knows beyond the board, read once a draw (`facts(board:)`):
    /// each ticket's run state, the ones an agent works, the held requests,
    /// the queue, the pull requests the GitHub poll read.
    struct Facts {
        var states: [UUID: RunState] = [:]
        var questions: [UUID: PendingQuestion] = [:]
        var approvals: [UUID: ApprovalInfo] = [:]
        /// Each ticket's live session, for Open session.
        var sessions: [UUID: UUID] = [:]

        /// Tickets wearing the frame.
        var waiting: Set<UUID> { Set(states.filter { BoardLogic.isWaitingOnYou($0.value) }.keys) }
    }

    /// One thing that needs you, and the words it is shown with.
    struct Item: Identifiable, Equatable {
        let kind: Kind
        let taskId: UUID
        /// Since when it needs you: oldest first.
        let since: Date
        /// "LUNA-48", or the title for a ticket with no project.
        let ticket: String
        /// A card's title ("Plan for LUNA-48 · Board: fixed stages") or a
        /// row's line after the ticket ("asks: “…”").
        let text: String
        var projectId: UUID? = nil
        /// The held request a row answers.
        var approval: ApprovalInfo? = nil
        var question: PendingQuestion? = nil

        var id: String { "\(kind.rawValue)-\(taskId.uuidString)" }
        var split: Split { kind.split }
    }

    /// A chip: a source of the stream, another source's (Slack's), and All.
    struct Tab: Identifiable, Equatable, Sendable {
        enum Tone: Equatable, Sendable { case plain, alarm }
        let id: String
        let label: String
        var symbol: String? = nil
        let count: Int
        var tone: Tone = .plain
    }

    /// All's id.
    nonisolated static let allTab = "all"

    /// The name the sidebar's old view had: a filter or saved view naming it opens the Inbox.
    nonisolated static let legacyView = "Waiting on you"

    // MARK: - Items

    /// Oldest first; a tie by ticket number, then kind.
    nonisolated static func sorted(_ items: [Item], board: Board) -> [Item] {
        let numbers = Dictionary(uniqueKeysWithValues: board.tasks.map { ($0.id, $0.number) })
        return items.sorted {
            if $0.since != $1.since { return $0.since < $1.since }
            let a = numbers[$0.taskId] ?? 0, b = numbers[$1.taskId] ?? 0
            return a != b ? a < b : $0.kind.rawValue < $1.kind.rawValue
        }
    }

    /// The one thing a ticket asks of you, or nil. An agent asking comes
    /// first (it holds the run), then a failed run, then the stage's gate,
    /// then a ticket gone quiet.
    nonisolated static func item(for t: BoardTask, board: Board, facts: Facts, now: Date = Date()) -> Item? {
        let ticket = board.displayId(of: t) ?? "“\(t.title)”"
        let state = facts.states[t.id]
        let run = t.runs.last
        func make(_ kind: Kind, since: Date, text: String) -> Item {
            Item(kind: kind, taskId: t.id, since: since, ticket: ticket, text: text, projectId: t.projectId)
        }
        // Answer: a held request first, then the harness's own word.
        if let q = facts.questions[t.id] {
            var i = make(.question, since: run?.waitingSince ?? run?.startedAt ?? t.updatedAt, text: "asks: “\(q.question)”")
            i.question = q
            return i
        }
        if let a = facts.approvals[t.id] {
            var i = make(.approval, since: run?.waitingSince ?? run?.startedAt ?? t.updatedAt, text: approvalLine(a))
            i.approval = a
            return i
        }
        if BoardLogic.isWaitingOnYou(state) {
            let why = run?.waitingReason?.trimmingCharacters(in: .whitespacesAndNewlines)
            let lead = state == .blocked ? "is blocked" : "waits on you"
            return make(.waiting, since: run?.waitingSince ?? run?.startedAt ?? t.updatedAt,
                        text: why.map { $0.isEmpty ? lead : "\(lead): \($0)" } ?? lead)
        }
        return nil
    }

    /// A length as the Inbox study writes it, spaced as Slack's and Teams'
    /// rows are ("13 m over"): "52 m", "1 h", "2 h 10 m", "1 d 5 h". The
    /// board's own cards keep their compact "52m" (`BoardClocks.span`).
    nonisolated static func span(_ t: TimeInterval) -> String {
        let m = max(0, Int(t / 60))
        if m >= 1440 {
            let d = m / 1440, h = (m % 1440) / 60
            return h > 0 ? "\(d) d \(h) h" : "\(d) d"
        }
        if m >= 60 {
            let h = m / 60, r = m % 60
            return r > 0 ? "\(h) h \(r) m" : "\(h) h"
        }
        return "\(m) m"
    }

    /// The tools that change files: their approval says so.
    nonisolated static let fileTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]

    /// What the held approval asks, by its tool: a command run (Bash), files
    /// changed (Edit, Write…), else the tool by its name ("WebFetch").
    enum ApprovalAsk: Equatable, Sendable {
        case command, files, tool(String)

        nonisolated init(tool: String) {
            if tool == "Bash" { self = .command } else if Inbox.fileTools.contains(tool) { self = .files } else { self = .tool(tool) }
        }

        /// The card's kind: a command's look, or a file change's.
        var cardKind: AgentApproval.Kind { self == .files ? .fileChange : .command }

        /// The card's head: "Wants to run a command", "Wants to change files", "Wants to use WebFetch".
        var title: String {
            switch self {
            case .command: "Wants to run a command"
            case .files: "Wants to change files"
            case .tool(let name): "Wants to use \(name)"
            }
        }
    }

    /// The row's line: "wants to run xcodebuild test", "wants to change files: Edit · IslandState.swift", "wants to use WebFetch · …".
    nonisolated static func approvalLine(_ a: ApprovalInfo) -> String {
        switch ApprovalAsk(tool: a.tool) {
        case .command: "wants to run \(a.command)"
        case .files: "wants to change files: \(a.command)"
        case .tool(let name): a.command.isEmpty || a.command == name ? "wants to use \(name)" : "wants to use \(a.command)"
        }
    }

    /// What needs you, the one rule the band's badge, the header's "N need
    /// you" and the notch's Up next count by: every item of the board's,
    /// and what asks you in Slack and Teams (Needs a reply and Decide,
    /// `InboxSlack.needingYou`, `InboxTeams.needingYou`), once each is set
    /// up. Waiting on others and For your information don't ask you: they
    /// count on their own tab ("Slack 4") and in All, never here.
    nonisolated static func needsYouCount(board: Int, slack: SlackItems.Sections?, teams: TeamsItems.Sections?) -> Int {
        board + (slack.map { InboxSlack.needingYou($0).count } ?? 0) + (teams.map { InboxTeams.needingYou($0).count } ?? 0)
    }

    /// The header's line: "10 need you · oldest first · act here, no card to open".
    nonisolated static func summary(count: Int, of total: Int? = nil) -> String {
        let head: String
        if let total, total != count { head = "\(count) of \(total) need you" }
        else { head = count == 0 ? "Nothing needs you" : "\(count) need\(count == 1 ? "s" : "") you" }
        return count == 0 ? head : head + " · late and pressing first · act here"
    }

    // MARK: - The old view

    /// A filter that names the sidebar's old "Waiting on you": it is the Inbox now.
    nonisolated static func opensInbox(_ f: BoardLogic.Filter) -> Bool {
        f.view.map(opensInbox(view:)) ?? false
    }

    nonisolated static func opensInbox(view name: String) -> Bool {
        name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(legacyView) == .orderedSame
    }

    /// The board's filter once the old view has opened the Inbox: its token
    /// gone, the search kept.
    nonisolated static func leavingOldView(_ f: BoardLogic.Filter) -> BoardLogic.Filter {
        guard opensInbox(f) else { return f }
        return BoardLogic.Filter(query: f.query)
    }
}
