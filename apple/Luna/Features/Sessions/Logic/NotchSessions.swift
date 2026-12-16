import Foundation
import LunaMachine
import BuddyEngine
import LunaDesign

/// One session as the notch's Sessions tab and its session view show it
/// (NotchSessions2 "The list"): a terminal one the `luna` mod reports (an
/// `AgentTask`) or one Luna runs (an `AgentSession`), in one list. A Claude
/// session Luna runs is both — its stream tells the notch in the hooks'
/// words (`RunNotch`) — and is listed once, as Luna's. Pure.
struct NotchSession: Identifiable, Equatable {
    enum Origin: Equatable {
        /// A terminal session: the mod speaks for it.
        case terminal
        /// A session Luna runs, by its window id.
        case luna(UUID)
    }

    /// The one chip a row shows: what is worth watching.
    enum Chip: Equatable {
        /// The ticket's spend against its budget: "$1.42/5".
        case cost(spent: Double, limit: Double)
        /// The ticket's stage clock past 80 %: "Build 3h20/4h".
        case clock(stage: String, elapsed: TimeInterval, limit: TimeInterval)
    }

    /// Where a harness says the run is: "Implementing", 1 of 5.
    struct Phase: Equatable {
        var name: String?
        let index: Int
        let total: Int
    }

    /// `claude_<session id>` for a terminal session, `luna_<uuid>` for one
    /// Luna runs: one id for its whole life, before and after its task appears.
    let id: String
    var origin: Origin
    var kind: AgentKind
    var title: String
    var project: String
    var state: BotState
    /// What it is doing now, or what it last did.
    var step: String
    var branch: String? = nil
    /// The board's ticket, as the board names it ("LUNA-47").
    var ticket: String? = nil
    var phase: Phase? = nil
    /// The ticket's spend and budget, and its stage clock, when it has them.
    var spend: Chip? = nil
    var clock: Chip? = nil
    var turnStartedAt: Date? = nil
    var lastActivity: Date = .distantPast
    /// The agent's own session id: what the Inbox's entries and `HookServer` name it by.
    var agentSessionId: String? = nil
    /// The turn ended and nothing started since: the row says Done.
    var done = false
    /// Which turn it is, for a session Luna runs: its newest taken prompt.
    /// Dismiss holds for that turn only; a terminal session's dismissal ends
    /// when its next turn starts (`NotchSessions.keptDismissals`).
    var turn: String? = nil
    /// What a done turn did; the live list fills it once per turn (`NotchSessionsLive`).
    var finish: SessionFeed.Finish? = nil
    /// A pull request the user linked to a Luna run from the window's branch menu.
    var linkedPullRequest: URL? = nil
    var model: String? = nil
    var effort: String? = nil
    var mode: String? = nil
    var context: ContextUsage? = nil
    var costUSD: Double? = nil
    /// The terminal app it runs in ("Ghostty"); nil for Luna's.
    var terminal: String? = nil
    /// Its folder, for git and the drop.
    var cwd: String? = nil

    var isLuna: Bool { if case .luna = origin { true } else { false } }
    /// The `AgentTask` it is, when it has one: what `focusId` and the hooks name it by.
    var taskId: String? {
        if !isLuna { return id }
        return kind == .claudeCode ? agentSessionId.map { "claude_\($0)" } : nil
    }
    /// Named by `id`: its own id, or its task's.
    func answers(to id: String?) -> Bool { id != nil && (self.id == id || taskId == id) }
    var lunaId: UUID? { if case .luna(let id) = origin { id } else { nil } }
    var waiting: Bool { state == .approval || state == .question }
    var working: Bool { [.working, .thinking, .searching].contains(state) }

    /// The one chip the row shows: a stage clock going amber beats the spend.
    var chip: Chip? {
        if case .clock(_, let e, let l)? = clock, l > 0, e / l >= 0.8 { return clock }
        return spend
    }
}

enum NotchSessions {
    /// A session Luna runs with no `AgentTask` (Codex, Apple's runner) is
    /// listed while it works, waits, or did something this long ago.
    nonisolated static let recent: TimeInterval = 30 * 60

    /// What the board knows of a run, by the agent's session id.
    struct BoardFacts: Equatable {
        var ticket: String? = nil
        var phase: NotchSession.Phase? = nil
        var spend: NotchSession.Chip? = nil
        var clock: NotchSession.Chip? = nil
    }

    /// Terminal and Luna-run sessions as one list, waiting first, then
    /// working, then what stopped, what is done and what rests; ties keep
    /// the order the sessions were first seen in, so rows never swap while
    /// they work. `began` is when each busy run's turn was first seen under way.
    nonisolated static func list(tasks: [AgentTask], runs: [AgentSession], board: [String: BoardFacts] = [:],
                                 branches: [String: String] = [:], dismissed: [String: String] = [:],
                                 began: [UUID: Date] = [:], names: [String: SessionName.Names] = [:],
                                 now: Date = Date()) -> [NotchSession] {
        var out: [NotchSession] = []
        var claimed: Set<String> = []
        for run in runs where run.kind.hasCLI || run.kind == .apple {
            let taskId = run.agentSessionId.map { "claude_\($0)" }
            let task = taskId.flatMap { id in tasks.first { $0.id == id } }
            if let task { claimed.insert(task.id) }
            let listed = task != nil || run.isBusy || now.timeIntervalSince(run.lastActivity) < recent
            guard listed, run.status != .ended else { continue }
            out.append(session(run: run, task: task, board: board, branches: branches, dismissed: dismissed, began: began[run.id]))
        }
        for task in tasks where AgentTask.isClaudeSession(task.id) && !claimed.contains(task.id) {
            out.append(session(task: task, board: board, branches: branches, dismissed: dismissed, names: names))
        }
        return sorted(out)
    }

    nonisolated static func rank(_ s: NotchSession) -> Int {
        if s.waiting { return 0 }
        if s.working { return 1 }
        if s.state == .error || s.state == .ratelimit { return 2 }
        if s.done { return 3 }
        return 4
    }

    /// By rank, then as first seen (Luna's runs, then the terminals, each in
    /// the order they came), then by id: never by activity, which moves
    /// several times a second while two sessions work.
    nonisolated static func sorted(_ list: [NotchSession]) -> [NotchSession] {
        list.enumerated().sorted { a, b in
            let ra = rank(a.element), rb = rank(b.element)
            if ra != rb { return ra < rb }
            if a.offset != b.offset { return a.offset < b.offset }
            return a.element.id < b.element.id
        }.map(\.element)
    }

    /// "2 working · 1 waiting · 1 done": what is none is left out.
    nonisolated static func counts(_ list: [NotchSession]) -> String {
        let working = list.filter(\.working).count, waiting = list.filter(\.waiting).count, done = list.filter(\.done).count
        return [(working, "working"), (waiting, "waiting"), (done, "done")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " · ")
    }

    /// "3 of 4" and where ‹ › go: round the list, never off its end.
    nonisolated static func step(from id: String, by delta: Int, in list: [NotchSession]) -> NotchSession? {
        guard !list.isEmpty else { return nil }
        let i = list.firstIndex { $0.id == id } ?? 0
        let n = list.count
        return list[((i + delta) % n + n) % n]
    }

    /// A chip in words: "$1.42/5", "Build 3h20/4h" in a row; "$0.60 of $5",
    /// "Build 3 h 20 m of 4 h" in the session's header.
    nonisolated static func chipText(_ c: NotchSession.Chip, short: Bool) -> String {
        switch c {
        case .cost(let spent, let limit):
            return short ? "\(SessionsSpend.money(spent))/\(number(limit))" : "\(SessionsSpend.money(spent)) of \(BoardBudget.money(limit))"
        case .clock(let stage, let elapsed, let limit):
            return short ? "\(stage) \(compact(elapsed))/\(compact(limit))" : "\(stage) \(NotchClockPill.words(elapsed: elapsed, limit: limit))"
        }
    }

    /// Amber from 80 %, red past it.
    nonisolated static func tone(_ c: NotchSession.Chip) -> BoardClocks.Clock.Tone {
        let f: Double
        switch c {
        case .cost(let s, let l): f = l > 0 ? s / l : 0
        case .clock(_, let e, let l): f = l > 0 ? e / l : 0
        }
        return f >= 1 ? .over : f >= 0.8 ? .warn : .plain
    }

    /// "5", "7.50".
    nonisolated static func number(_ v: Double) -> String {
        v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.2f", v)
    }

    /// "3h20", "45m", "4h".
    nonisolated static func compact(_ t: TimeInterval) -> String {
        let m = max(0, Int(t / 60))
        if m < 60 { return "\(m)m" }
        return m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h\(String(format: "%02d", m % 60))"
    }

    /// A done row's line: "Done · PR #28 · +45 −12", or its last line.
    nonisolated static func doneLine(pr: Int?, added: Int, removed: Int, last: String?) -> String {
        var parts = ["Done"]
        if let pr { parts.append("PR #\(pr)") }
        if added + removed > 0 { parts.append("+\(added) −\(removed)") }
        if parts.count == 1, let last, !last.isEmpty { parts.append(last) }
        return parts.joined(separator: " · ")
    }

    // MARK: - From the two sources

    nonisolated static func session(task: AgentTask, board: [String: BoardFacts], branches: [String: String],
                                    dismissed: [String: String], names: [String: SessionName.Names] = [:]) -> NotchSession {
        let sid = String(task.id.dropFirst("claude_".count))
        // The session's name (the user's, else Claude Code's), else its project's.
        let title = names[sid].flatMap { $0.custom ?? $0.ai } ?? task.name
        var s = NotchSession(id: task.id, origin: .terminal, kind: task.agentKind, title: title, project: task.name,
                             state: task.state, step: task.steps.last ?? "")
        s.agentSessionId = sid
        s.branch = branches[sid]
        s.turnStartedAt = task.turnStartedAt
        s.lastActivity = task.lastActivity
        s.model = task.model.map(AgentTask.displayModel)
        s.mode = task.permissionMode.flatMap(AgentTask.displayMode) ?? (task.permissionMode == nil ? nil : "Standard")
        s.context = task.context
        s.costUSD = task.costUSD
        s.terminal = task.terminalBundleId.map(TerminalFacts.appName)
        s.cwd = task.sessionCwd
        apply(board[sid], to: &s)
        // A turn ended and none began since; Dismiss puts it away until the
        // next starts (`keptDismissals`), whatever else the session says meanwhile.
        let rested = task.state == .finished || (task.state == .idle && task.turnStepStart != nil && task.turnStartedAt == nil)
        s.done = rested && dismissed[task.id] == nil
        if s.done { s.state = .finished }
        return s
    }

    nonisolated static func session(run: AgentSession, task: AgentTask?, board: [String: BoardFacts], branches: [String: String],
                                    dismissed: [String: String], began: Date? = nil) -> NotchSession {
        let id = "luna_\(run.id.uuidString)"
        let state: BotState = run.limited ? .ratelimit : run.status.botState
        var s = NotchSession(id: id, origin: .luna(run.id), kind: run.kind, title: run.title, project: run.cwd.lastPathComponent,
                             state: state, step: step(run.messages, status: run.status))
        s.agentSessionId = run.agentSessionId
        s.branch = run.agentSessionId.flatMap { branches[$0] }
        // The task's clock, else the earliest of its tools' and when the turn was first seen.
        s.turnStartedAt = run.isBusy ? task?.turnStartedAt ?? [began, turnStart(run.messages)].compactMap { $0 }.min() : nil
        // A busy run's activity moves with every streamed beat; its row shows
        // the turn's clock instead, so the list holds still while it streams.
        s.lastActivity = run.isBusy ? s.turnStartedAt ?? run.lastActivity : run.lastActivity
        s.turn = turnKey(run.messages)
        s.model = run.chosenModel.map { ModelNames.chip(chosen: $0, effort: nil, kind: run.kind, models: run.models) }
            ?? run.model.map(AgentTask.displayModel)
        s.effort = run.effort.map { AgentComposerWords.effort(run.kind, $0) }
        s.mode = AgentComposerWords.mode(run.kind, run.mode)
        if let used = run.contextUsed, let window = run.contextWindow, window > 0 {
            s.context = ContextUsage(tokens: used, window: window, percent: min(100, used * 100 / window))
        }
        s.costUSD = run.costUSD
        s.cwd = run.cwd.path
        s.linkedPullRequest = run.linkedPullRequest
        if let sid = run.agentSessionId { apply(board[sid], to: &s) }
        let rested = run.status == .idle && run.lastTurn != nil
        s.done = rested && dismissed[id] != s.turn
        if s.done { s.state = .finished }
        return s
    }

    private nonisolated static func apply(_ facts: BoardFacts?, to s: inout NotchSession) {
        guard let facts else { return }
        s.ticket = facts.ticket
        s.phase = facts.phase
        s.spend = facts.spend
        s.clock = facts.clock
    }

    /// A Luna-run session's line: its subagents at work, else the newest tool
    /// call, else the newest reply.
    nonisolated static func step(_ messages: [AgentMessage], status: AgentStatus) -> String {
        let turn = SessionFeed.lastTurn(messages)
        let running = turn.compactMap(\.tool?.subagent).filter { $0.status == .running }
        if running.count > 1 {
            let doing = running.first.map { $0.activity.isEmpty ? $0.lastTool.lowercased() : $0.activity.lowercased() } ?? ""
            return "\(running.count) subagents" + (doing.isEmpty ? "" : " · \(doing)")
        }
        if let tool = turn.last(where: { $0.tool != nil })?.tool { return tool.label.replacingOccurrences(of: " · ", with: " ") }
        if let reply = messages.last(where: { $0.role == .assistant }) {
            // A first line still arriving would change the row at every beat.
            let busy = [.working, .approval, .question].contains(status)
            if busy, reply.id == messages.last?.id, !SessionFeed.hasWholeFirstLine(reply.text) { return "Replying" }
            return SessionFeed.firstLine(reply.text)
        }
        return status.label
    }

    /// The turn a run is in: its newest prompt the agent took.
    nonisolated static func turnKey(_ messages: [AgentMessage]) -> String {
        messages.last { $0.role == .user && $0.waiting == nil }?.id.uuidString ?? ""
    }

    // MARK: - Dismiss

    /// Dismiss on a done session: put away for this turn. Entries for
    /// sessions no longer listed go, so the record never outgrows the list.
    nonisolated static func dismissing(_ s: NotchSession, in dismissed: [String: String], listed: [NotchSession]) -> [String: String] {
        let ids = Set(listed.map(\.id))
        var kept = dismissed.filter { ids.contains($0.key) }
        kept[s.id] = s.turn ?? ""
        return kept
    }

    /// A terminal session's dismissal ends when its next turn starts (its
    /// `turnStartedAt` set again), or when the session is gone. Runs' entries
    /// carry their turn and are left alone.
    nonisolated static func keptDismissals(_ dismissed: [String: String], tasks: [AgentTask]) -> [String: String] {
        dismissed.filter { id, _ in
            guard AgentTask.isClaudeSession(id) else { return true }
            guard let task = tasks.first(where: { $0.id == id }) else { return false }
            return task.turnStartedAt == nil
        }
    }

    // MARK: - The composer

    /// A terminal session hears the notch only while its mod polls: the poll
    /// is a long one, back to back, so a gap this long means nobody listens.
    nonisolated static let listening: TimeInterval = 15

    /// A terminal session's composer and chips show only while its mod polls.
    nonisolated static func listens(lastPoll: Date?, now: Date) -> Bool {
        guard let lastPoll else { return false }
        return now.timeIntervalSince(lastPoll) < listening
    }

    private nonisolated static func turnStart(_ messages: [AgentMessage]) -> Date? {
        SessionFeed.lastTurn(messages).compactMap(\.tool?.startedAt).min()
    }
}

/// The words the window's composer uses for an effort and a mode, for the
/// notch's meta line ("Opus 5.5 · High · Standard").
enum AgentComposerWords {
    nonisolated static func effort(_ kind: AgentKind, _ effort: String) -> String {
        AgentComposer.efforts(kind).first { $0.id == effort }?.label ?? effort.capitalized
    }

    nonisolated static func mode(_ kind: AgentKind, _ mode: String) -> String {
        AgentComposer.modes(kind).first { $0.id == mode }?.label ?? mode
    }
}
