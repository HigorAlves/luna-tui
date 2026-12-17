import Foundation
import LunaMachine
import BuddyEngine

/// The notch's Inbox: everything that needs you, as one queue the notch
/// takes one at a time (docs/design/island/island-redesign.html, "Inbox"). Pure:
/// what each source holds goes in (`Sources`), the entries, their words, their
/// buttons and their keys come out. `NeedsYou` counts these same entries, so
/// the header's "N need you", the closed island's rung and the queue always
/// agree.
///
/// The order: what blocks an agent first (approvals and questions, as they
/// arrived), then the board's items, the pull requests, the P0 messages, each
/// group oldest first. The notch answers a held request only through
/// `HookServer.decide` / `answerQuestion`, a plan only through the board's
/// gate, and opens the window for anything that needs more than a word.
enum InboxQueue {

    // MARK: - What waits

    enum Kind: String, CaseIterable, Sendable {
        /// A tool call held for Allow or Deny.
        case approval
        /// A question held for its answer.
        case question
        /// The board's: a plan to approve, a pull request to merge,
        /// a harness waiting on you, a run that failed, a ticket gone quiet.
        case plan, ship, waiting, failed, stale
        /// A pull request asking for your review.
        case review
        /// Your pull request with a red check.
        case checks
        /// A P0 message in Slack or Teams.
        case message
        /// A step only you can do, an agent's `needs_you` (Labs: Session tools).
        case step
        /// A working session gone quiet (`StallWatch`, Labs: Session tools).
        case quiet
        /// What a session proposes (`ProposalDesk`): the notch only opens its card.
        case proposal
        /// The Luna machine's: a pull request of no other kind,
        /// and what it waits for itself (a draft, a base image, a budget, a login).
        case pull, machine

        /// The only kinds the notch opens for unasked.
        var blocksAnAgent: Bool { self == .approval || self == .question }

        /// Which group it sorts in: held requests, the board's, pull requests, messages.
        var group: Int {
            switch self {
            case .approval, .question: 0
            case .plan, .ship, .waiting, .failed, .stale, .step, .quiet, .proposal, .machine: 1
            case .review, .checks, .pull: 2
            case .message: 3
            }
        }

        /// Its segment's colour on the stories bar: amber an approval, cyan a
        /// question, violet a plan, white a pull request or a message; red
        /// keeps its meaning for a failed run or a red check.
        var hex: String {
            switch self {
            case .approval: BotState.approval.hex
            case .question: BotState.question.hex
            case .plan: BotState.thinking.hex
            case .failed, .checks: BotState.error.hex
            case .ship, .waiting, .stale, .review, .message, .pull, .machine: "#FFFFFF"
            case .step, .quiet, .proposal: BotState.approval.hex
            }
        }

        /// The card's first word.
        var label: String {
            switch self {
            case .approval: "ALLOW?"
            case .question: "QUESTION"
            case .plan: "PLAN"
            case .ship: "SHIP"
            case .waiting: "WAITING"
            case .failed: "FAILED"
            case .stale: "STALE"
            case .review: "REVIEW"
            case .checks: "CHECKS"
            case .message: "P0"
            case .step: "YOUR STEP"
            case .quiet: "QUIET"
            case .proposal: "PROPOSAL"
            case .pull: "PULL REQUEST"
            case .machine: "MACHINE"
            }
        }

        /// The row's glyph, an SF Symbol.
        var symbol: String {
            switch self {
            case .approval: "hand.raised.fill"
            case .question: "questionmark.circle.fill"
            case .plan: "checkmark.seal.fill"
            case .ship: "shippingbox.fill"
            case .waiting: "hand.raised"
            case .failed: "exclamationmark.triangle.fill"
            case .stale: "hourglass"
            case .review: "eye.fill"
            case .checks: "xmark.circle.fill"
            case .message: "exclamationmark.bubble.fill"
            case .step: "person.crop.circle.badge.checkmark"
            case .quiet: "zzz"
            case .proposal: "tray.and.arrow.up.fill"
            case .pull: "arrow.triangle.pull"
            case .machine: "tray.fill"
            }
        }

        /// The board's kinds, as the queue names them; a held request is the queue's own.
        nonisolated init?(_ kind: Inbox.Kind) {
            switch kind {
            case .waiting: self = .waiting
            case .approval, .question: return nil
            }
        }
    }

    /// What the board knows of a ticket, for its card.
    struct Ticket: Equatable, Sendable {
        /// "LUNA-48", or the title in quotes for a ticket with no project.
        var display: String
        var title: String
        var project: String? = nil
        /// Its stage's name: "Triage".
        var stage: String = ""
        var priority: BoardPriority = .none
        var criteria: [BoardCheck] = []
        var estimateMinutes: Int? = nil
        var subtasks = 0
        /// Questions its agent asked in this stage.
        var questions = 0
        /// Start can run it on this Mac (`RunController.canStart`).
        var canStart = false
    }

    /// A P0 message, as the queue shows it.
    struct Message: Equatable, Sendable {
        enum Source: String, Sendable { case slack, teams }
        var source: Source
        var itemId: String
        /// "Mika".
        var author: String
        /// "#incidents".
        var place: String
        var text: String
        var since: Date
    }

    /// Who asks, for a held request: "Codex in the assistant", and the project.
    struct Asker: Equatable, Sendable {
        var who: String
        var project: String? = nil
    }

    /// A proposal, as the queue shows it: its words and whose, never what it would send.
    struct Proposal: Identifiable, Equatable, Sendable {
        var id: UUID
        var session: UUID
        var title: String
        var destination: String
        var who: String
        var since: Date
    }

    /// One thing that needs you.
    struct Entry: Identifiable, Equatable {
        let id: String
        let kind: Kind
        /// Since when it needs you.
        let since: Date
        var approval: ApprovalInfo? = nil
        var question: PendingQuestion? = nil
        /// The board's item, and its ticket.
        var item: Inbox.Item? = nil
        var ticket: Ticket? = nil
        var pr: GitHubPullRequest? = nil
        /// An agent can take the pull request from here (`GitInbox.blocker` says nothing stands in the way).
        var agentReady = false
        /// A machine is connected: the pull request opens in Git, else on GitHub.
        var git = true
        var message: Message? = nil
        var asker: Asker? = nil
        /// A step only you can do, and the session that asked.
        var step: SessionAsks.Step? = nil
        /// A session gone quiet.
        var quiet: StallWatch.Quiet? = nil
        /// What a session proposes.
        var proposal: Proposal? = nil
        /// What the Luna machine says waits.
        var machine: MachineInbox.Item? = nil
        /// The agent's own session id, for Open session.
        var sessionId: String? { approval?.sessionId ?? question?.sessionId }
    }

    /// What every source holds now.
    struct Sources {
        var approvals: [ApprovalInfo] = []
        /// Held questions, and a question seen only on its way (display-only).
        var questions: [PendingQuestion] = []
        /// The board's items, oldest first (`Inbox.items`).
        var board: [Inbox.Item] = []
        var tickets: [UUID: Ticket] = [:]
        var reviews: [GitHubPullRequest] = []
        var redChecks: [GitHubPullRequest] = []
        /// Pull requests an agent is working on: not waiting on you.
        var agentAtWork: Set<String> = []
        /// Pull requests an agent could take from the notch.
        var agentReady: Set<String> = []
        /// A machine is connected: agents and Git's window may take a pull request.
        var git = true
        var messages: [Message] = []
        /// Steps only you can do, agents' `needs_you` (Labs: Session tools).
        var steps: [SessionAsks.Step] = []
        /// Working sessions gone quiet (Labs: Session tools).
        var quiet: [StallWatch.Quiet] = []
        /// What sessions propose (Labs: Session tools).
        var proposals: [Proposal] = []
        /// Who asks, by the agent's session id.
        var askers: [String: Asker] = [:]
        /// What the Luna machine says waits, its Slack's P0s among `messages`.
        var machine: [MachineCard] = []
        /// Entries snoozed from the notch, until when.
        var snoozed: [String: Date] = [:]
        var now = Date()
    }

    /// Everything that needs you, in the queue's order.
    nonisolated static func entries(_ s: Sources) -> [Entry] {
        var blocking: [Entry] = s.approvals.map {
            Entry(id: "approval-\($0.id.uuidString)", kind: .approval, since: $0.since, approval: $0, asker: s.askers[$0.sessionId])
        }
        blocking += s.questions.map {
            Entry(id: "question-\($0.id)", kind: .question, since: $0.since, question: $0, asker: s.askers[$0.sessionId])
        }
        var board: [Entry] = []
        for item in s.board {
            guard let kind = Kind(item.kind) else { continue }
            board.append(Entry(id: item.id, kind: kind, since: item.since, item: item, ticket: s.tickets[item.taskId]))
        }
        board += s.steps.map { Entry(id: "step-\($0.id.uuidString)", kind: .step, since: $0.since, step: $0) }
        board += s.quiet.map { Entry(id: "quiet-\($0.session.uuidString)", kind: .quiet, since: $0.since, quiet: $0) }
        board += s.proposals.map { Entry(id: "proposal-\($0.id.uuidString)", kind: .proposal, since: $0.since, proposal: $0) }
        var pulls: [Entry] = []
        for pr in s.reviews where !s.agentAtWork.contains(pr.id) {
            pulls.append(Entry(id: "review-\(pr.id)", kind: .review, since: opened(pr), pr: pr, agentReady: s.git && s.agentReady.contains(pr.id), git: s.git))
        }
        for pr in s.redChecks where !s.agentAtWork.contains(pr.id) {
            pulls.append(Entry(id: "checks-\(pr.id)", kind: .checks, since: pr.updatedAt, pr: pr, agentReady: s.git && s.agentReady.contains(pr.id), git: s.git))
        }
        for card in s.machine {
            let e = machineEntry(card, git: s.git, ready: s.agentReady)
            if e.kind.group == 2 { pulls.append(e) } else { board.append(e) }
        }
        let messages = s.messages.map {
            Entry(id: "\($0.source.rawValue)-\($0.itemId)", kind: .message, since: $0.since, message: $0)
        }
        // Each group oldest first; a tie keeps the source's own order.
        let all = [blocking, board, pulls, messages].flatMap(oldestFirst)
        return all.filter { (s.snoozed[$0.id].map { $0 > s.now }) != true }
    }

    /// Oldest first, keeping the order given on a tie (Swift's sort is not stable).
    nonisolated static func oldestFirst(_ entries: [Entry]) -> [Entry] {
        entries.enumerated().sorted { ($0.element.since, $0.offset) < ($1.element.since, $1.offset) }.map(\.element)
    }

    /// When a pull request was opened, else when it last moved.
    nonisolated static func opened(_ pr: GitHubPullRequest) -> Date {
        pr.createdAt == .distantPast ? pr.updatedAt : pr.createdAt
    }

    /// The entry the notch opens on unasked: the oldest that blocks an agent.
    nonisolated static func firstBlocking(_ entries: [Entry]) -> Entry? {
        entries.first { $0.kind.blocksAnAgent }
    }

    // MARK: - Words

    /// An age as the card writes it: "40 s", "12 m", "3 h", "3 d".
    nonisolated static func age(_ since: Date, now: Date) -> String {
        let t = max(0, now.timeIntervalSince(since))
        if t < 60 { return "\(Int(t)) s" }
        if t < 3600 { return "\(Int(t / 60)) m" }
        if t < 86400 { return "\(Int(t / 3600)) h" }
        return "\(Int(t / 86400)) d"
    }

    /// The card's first word, with a question's part: "QUESTION · 1 of 2".
    nonisolated static func label(_ e: Entry) -> String {
        if e.kind == .question, let part = e.question?.progress { return "\(e.kind.label) · \(part)" }
        if let item = e.machine { return machineLabel(item, e.kind) }
        return e.kind.label
    }

    /// The line after it: who, where, how long.
    /// "Codex in the assistant · luna-notch · 40 s ago", "LUNA-48 · luna-notch · Triage",
    /// "pandacode #212 · mkato · 3 d".
    nonisolated static func meta(_ e: Entry, now: Date) -> String {
        if e.machine != nil, e.pr == nil { return machineMeta(e, now: now) }
        var parts: [String?]
        switch e.kind {
        case .approval:
            parts = [e.asker?.who ?? "Claude Code", e.asker?.project, "\(age(e.since, now: now)) ago"]
        case .question:
            parts = [e.asker?.who ?? "Claude Code", e.asker?.project]
        case .plan, .ship, .waiting, .failed, .stale:
            parts = [e.ticket?.display ?? e.item?.ticket, e.ticket?.project, e.ticket?.stage]
        case .review:
            parts = e.pr.map { ["\(GitInbox.shortName($0.repository)) #\($0.number)", GitHubLogin.author($0.author), age(e.since, now: now)] } ?? []
        case .checks:
            parts = e.pr.map { ["\(GitInbox.shortName($0.repository)) #\($0.number)", "checks failing", age(e.since, now: now)] } ?? []
        case .message:
            parts = e.message.map { [$0.author, $0.place, age(e.since, now: now)] } ?? []
        case .step:
            parts = [e.step?.who, e.step?.project, "\(age(e.since, now: now)) ago"]
        case .quiet:
            parts = [e.quiet?.who, e.quiet?.project]
        case .proposal:
            parts = [e.proposal?.who, "\(age(e.since, now: now)) ago"]
        case .pull, .machine:
            parts = []
        }
        return parts.compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    }

    /// The card's title.
    nonisolated static func title(_ e: Entry) -> String {
        if let item = e.machine, e.pr == nil { return e.ticket?.title ?? item.title }
        return switch e.kind {
        case .approval: e.approval.map { Inbox.ApprovalAsk(tool: $0.tool).title } ?? "Wants to use a tool"
        case .question: e.question?.question ?? ""
        case .plan, .ship, .waiting, .failed, .stale: e.ticket?.title ?? e.item?.text ?? ""
        case .review, .checks: e.pr?.title ?? ""
        case .message: e.message?.text ?? ""
        case .step: e.step?.title ?? ""
        case .quiet: StallWatch.title(since: e.since, now: Date())
        case .proposal: e.proposal?.title ?? ""
        case .pull, .machine: ""
        }
    }

    /// A compact row's line: what it asks, after who asks.
    /// "wants to run xcodebuild test", "asks: Which stale cards…?", "Plan · Board: fixed stages".
    nonisolated static func line(_ e: Entry) -> String {
        if let item = e.machine, e.pr == nil { return item.why }
        return switch e.kind {
        case .approval: e.approval.map(Inbox.approvalLine) ?? ""
        case .question: "asks: \(title(e))"
        case .plan: "plan · \(title(e))"
        case .ship: "ship · \(title(e))"
        case .waiting, .failed, .stale: e.item?.text ?? title(e)
        case .review: "review · \(title(e))"
        case .checks: "checks failing · \(title(e))"
        case .message: title(e)
        case .step: "asks you: \(title(e))"
        case .quiet: "has gone quiet"
        case .proposal: "proposes: \(title(e))"
        case .pull, .machine: ""
        }
    }

    /// A compact row's who: the agent, the ticket, the repository, the author.
    nonisolated static func who(_ e: Entry) -> String {
        if let item = e.machine, e.pr == nil { return e.ticket?.display ?? item.title }
        return switch e.kind {
        case .approval, .question: e.asker?.who ?? "Claude Code"
        case .plan, .ship, .waiting, .failed, .stale: e.ticket?.display ?? e.item?.ticket ?? ""
        case .review, .checks: e.pr.map { "\(GitInbox.shortName($0.repository)) #\($0.number)" } ?? ""
        case .message: e.message?.author ?? ""
        case .step: e.step?.who ?? ""
        case .quiet: e.quiet?.who ?? ""
        case .proposal: e.proposal?.who ?? ""
        case .pull, .machine: ""
        }
    }

    /// A plan's four numbers: criteria, estimate, subtasks, questions.
    nonisolated static func planNumbers(_ t: Ticket) -> [(value: String, label: String)] {
        [(String(t.criteria.count), t.criteria.count == 1 ? "criterion" : "criteria"),
         (t.estimateMinutes.map { Inbox.span(TimeInterval($0 * 60)) } ?? "—", "estimate"),
         (String(t.subtasks), t.subtasks == 1 ? "subtask" : "subtasks"),
         (t.questions == 0 ? "no" : String(t.questions), t.questions == 1 ? "question" : "questions")]
    }

    /// The criteria as one line of ticks: "✓ Eight stages · ✓ Approve is a click".
    nonisolated static func criteriaLine(_ t: Ticket) -> String? {
        t.criteria.isEmpty ? nil : t.criteria.map { "\($0.done ? "✓" : "○") \($0.text)" }.joined(separator: " · ")
    }

    /// A pull request's facts on the card: "5 of 5 checks", its base, its threads.
    nonisolated static func pullFacts(_ pr: GitHubPullRequest) -> [String] {
        let c = GitChecks.of(pr)
        var out: [String] = []
        switch c.state {
        case .none: out.append("no checks")
        case .failure: out.append("\(c.failed.count) of \(c.total) checks failing")
        case .pending: out.append("checks running")
        case .success: out.append(c.total > 0 ? "\(c.passed) of \(c.total) checks" : "checks passing")
        }
        if !pr.base.isEmpty { out.append("into \(pr.base)") }
        if pr.unresolvedThreads > 0 { out.append(pr.unresolvedThreads == 1 ? "1 open thread" : "\(pr.unresolvedThreads) open threads") }
        if pr.hasConflicts { out.append("conflicts") }
        return out
    }

    // MARK: - Buttons

    /// What a button does. Each is a path Luna already has; none sends,
    /// merges or replies from the notch.
    enum Action: String, CaseIterable, Sendable {
        case allow, alwaysAllow, deny, openSession
        case answer, skip
        case reply
        case reviewWithAgent, fixWithAgent, openInGit, snooze
        case replyMessage, done
        /// A step only you can do: Done and Not now, told to its agent.
        case stepDone, notNow
        /// A session gone quiet: the nudge steered in, the turn stopped, or another wait.
        case askWhere, stopTurn, keepWaiting
        /// A proposal's card, in the window: the only thing the notch does with one.
        case openProposal
        /// The Luna machine's item, where it is acted on: its ticket, its pull request, its view.
        case openMachine
    }

    /// One button on a card.
    struct Button: Equatable, Sendable {
        enum Style: Equatable, Sendable {
            /// The buddy's colour, its key after the title.
            case primary
            case secondary
            /// Quiet text at the row's end: "Open session ↗", "Skip ⇥".
            case link
        }
        let action: Action
        let title: String
        var style: Style = .secondary
        /// The key that does the same: "↩", "⌫", "⇥", "S".
        var key: String? = nil
        /// It opens Luna's window on the item: "↗".
        var opensWindow = false
    }

    /// The card's buttons, the primary first. `picks` is how many options a
    /// multi-select question has ticked.
    nonisolated static func buttons(_ e: Entry, picks: Int = 0) -> [Button] {
        if let item = e.machine { return machineButtons(e, item) }
        switch e.kind {
        case .approval:
            return [Button(action: .allow, title: "Allow", style: .primary, key: "↩"),
                    Button(action: .alwaysAllow, title: "Always allow"),
                    Button(action: .deny, title: "Deny", key: "⌫"),
                    Button(action: .openSession, title: "Open session", style: .link, opensWindow: true)]
        case .question:
            guard e.question?.answerable == true else {
                // Seen on its way, not held: it is answered in the terminal.
                return [Button(action: .openSession, title: "Open session", style: .primary, key: "↩", opensWindow: true),
                        Button(action: .skip, title: "Skip", style: .link, key: "⇥")]
            }
            let multi = e.question?.multiSelect == true
            return [Button(action: .answer, title: multi && picks > 0 ? "Answer \(picks)" : "Answer", style: .primary, key: "↩"),
                    Button(action: .skip, title: "Skip", style: .link, key: "⇥")]
        case .waiting:
            return [Button(action: .reply, title: "Reply…", style: .primary, key: "↩", opensWindow: true)]
        case .review, .checks:
            let agent: Action = e.kind == .review ? .reviewWithAgent : .fixWithAgent
            var out: [Button] = []
            if e.agentReady { out.append(Button(action: agent, title: e.kind == .review ? "Review it (agent)" : "Fix it (agent)", style: .primary, key: "↩")) }
            out.append(Button(action: .openInGit, title: e.git ? "Open in Git" : "Open on GitHub", style: out.isEmpty ? .primary : .secondary,
                              key: out.isEmpty ? "↩" : nil, opensWindow: e.git))
            out.append(Button(action: .snooze, title: "Snooze 1 h", key: "S"))
            return out
        case .message:
            return [Button(action: .replyMessage, title: "Reply to \(e.message?.author ?? "them")", style: .primary, key: "↩", opensWindow: true),
                    Button(action: .done, title: "Done"),
                    Button(action: .snooze, title: "Snooze 1 h", key: "S")]
        case .step:
            return [Button(action: .stepDone, title: "Done", style: .primary, key: "↩"),
                    Button(action: .notNow, title: "Not now", key: "⌫"),
                    Button(action: .openSession, title: "Open session", style: .link, opensWindow: true)]
        case .quiet:
            return [Button(action: .askWhere, title: "Ask where it is", style: .primary, key: "↩"),
                    Button(action: .stopTurn, title: "Stop the turn"),
                    Button(action: .keepWaiting, title: "Keep waiting")]
        case .proposal:
            // No key here accepts it: ↩ only goes to the card, where its text is whole.
            return [Button(action: .openProposal, title: "Read the card", style: .primary, key: "↩", opensWindow: true)]
        case .plan, .ship, .failed, .stale, .pull, .machine:
            // The machine's gates are `machineButtons`, above.
            return []
        }
    }

    /// What ↩ does: the card's primary.
    nonisolated static func primary(_ e: Entry, picks: Int = 0) -> Action? {
        buttons(e, picks: picks).first?.action
    }

    /// What ⌫ does: Deny a permission. Never a question's answer.
    nonisolated static func refusal(_ e: Entry) -> Action? {
        // The machine's gates are sent back from the ticket, where the note is written.
        if e.machine != nil { return e.kind == .plan || e.kind == .ship ? .openMachine : nil }
        return switch e.kind {
        case .approval: .deny
        case .step: .notNow
        default: nil
        }
    }

    /// S snoozes an hour: messages and pull requests only.
    nonisolated static func snoozes(_ e: Entry) -> Bool {
        e.machine != nil || e.kind == .review || e.kind == .checks || e.kind == .message
    }

    /// How long Snooze holds an entry back.
    nonisolated static let snoozeFor: TimeInterval = 3600

    // MARK: - Keys

    /// The keys, the same on every kind (`IslandWindowController.takeKeys`,
    /// only while the Inbox shows).
    enum Key: Equatable, Sendable {
        /// ↩: Allow, Answer, Approve.
        case primary
        /// ⌫: Deny, Send back.
        case refuse
        /// 1–4: pick or tick an option.
        case pick(Int)
        /// ← →.
        case step(Int)
        /// ⇥: skip for now; it stays in the queue.
        case skip
        /// ⌘↩: the item in the window.
        case openInWindow
        /// S: snooze an hour.
        case snooze
        /// esc: close; the queue keeps its place.
        case close
    }

    /// A key press as the Inbox reads it; nil leaves it to whoever else
    /// wants it (⌘W, ⌥ anything).
    nonisolated static func key(code: UInt16, command: Bool, otherModifiers: Bool) -> Key? {
        guard !otherModifiers else { return nil }
        if command { return code == 36 || code == 76 ? .openInWindow : nil }
        switch code {
        case 36, 76: return .primary
        case 51, 117: return .refuse
        case 18, 83: return .pick(1)
        case 19, 84: return .pick(2)
        case 20, 85: return .pick(3)
        case 21, 86: return .pick(4)
        case 123: return .step(-1)
        case 124: return .step(1)
        case 48: return .skip
        case 1: return .snooze
        case 53: return .close
        default: return nil
        }
    }

    /// A held key's repeats move through the queue, and do nothing else: one
    /// press, one answer.
    nonisolated static func repeats(_ key: Key) -> Bool {
        if case .step = key { return true }
        return false
    }

    /// A card that just came up takes no answer for this long: a second
    /// press meant for the card before never lands on the one after.
    nonisolated static let settle: TimeInterval = 0.35

    nonisolated static func settled(since: Date?, now: Date) -> Bool {
        since.map { now.timeIntervalSince($0) >= settle } ?? true
    }

    /// A question's options as the card lays them out: four slots in two
    /// columns, the last "Other…" when a typed answer is allowed.
    nonisolated static func options(_ q: PendingQuestion) -> [String] {
        let other = q.answerable && q.allowsFreeText
        return Array(q.options.prefix(other ? 3 : 4))
    }

    /// The label of the slot after the options, when there is one.
    nonisolated static let otherLabel = "Other…"
}
