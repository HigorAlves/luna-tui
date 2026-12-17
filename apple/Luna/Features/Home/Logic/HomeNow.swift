import Foundation
import BuddyEngine

/// Home's decisions, pure (NotchHome): one session's hero — its phase, its
/// stage stepper, its project and title — the session rows' phase dots, and
/// with nothing running the day as three numbers and what to start.
enum HomeNow {
    /// One session, as the hero draws it.
    struct Hero: Equatable, Sendable {
        /// "IMPLEMENTING · phase 3 of 5", or the session's state word.
        var kicker: String
        /// The project: "luna-notch".
        var project: String?
        /// The ticket's title, or the session's name.
        var title: String
        /// The run's phases, named, as its harness lists them; empty for a plain session.
        var phases: [String] = []
        /// Where the run is, 1-based; nil with no phases.
        var current: Int? = nil
        /// What it is doing now: "Edit HookServer.swift".
        var step: String?
    }

    /// A state's word on the hero, the study's: WORKING, WAITING, ASKING.
    nonisolated static func word(_ s: BotState) -> String {
        switch s {
        case .working: "WORKING"
        case .thinking: "THINKING"
        case .searching: "SEARCHING"
        case .approval: "WAITING"
        case .question: "ASKING"
        case .error: "ERROR"
        case .finished: "DONE"
        case .ratelimit: "LIMITED"
        default: "IDLE"
        }
    }

    /// The board ticket a Luna-run session works for: the one whose live run
    /// is that session (the island's task id is "claude_<session>").
    nonisolated static func ticket(forTask id: String, board: Board) -> BoardTask? {
        board.tasks.first { t in
            guard !t.isDone, let run = t.runs.last, run.endedAt == nil, let sid = run.agentSessionId else { return false }
            return "claude_\(sid)" == id
        }
    }

    /// The hero for a session: a board run's phase from its harness, with the
    /// recipe's phase names for the stepper; a plain session its state only.
    nonisolated static func hero(_ task: AgentTask, ticket: BoardTask?, board: Board, phaseNames: [String]) -> Hero {
        let folder = task.sessionCwd.map { URL(fileURLWithPath: $0).lastPathComponent }
        let project = ticket.flatMap { board.project($0.projectId)?.name } ?? folder
        let step = task.steps.last
        guard let ticket, let run = ticket.runs.last else {
            return Hero(kicker: word(task.state), project: project == task.name ? nil : project, title: task.name, step: step)
        }
        let index = run.phaseIndex, total = run.totalPhases ?? (phaseNames.isEmpty ? nil : phaseNames.count)
        let head = (run.phase.map(phaseWord) ?? word(task.state))
        guard let index, let total, total > 0 else {
            return Hero(kicker: head, project: project, title: ticket.title, step: step)
        }
        let names = phaseNames.count == total ? phaseNames : (1...total).map { "Phase \($0)" }
        return Hero(kicker: "\(head) · phase \(index) of \(total)", project: project, title: ticket.title,
                    phases: names, current: min(max(index, 1), total), step: step)
    }

    /// A harness's phase as the hero's word: "implement" → "IMPLEMENTING";
    /// a name it doesn't know is said as written ("qa" → "QA").
    nonisolated static func phaseWord(_ phase: String) -> String {
        let p = phase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { return "WORKING" }
        let doing = ["plan": "planning", "triage": "triaging", "implement": "implementing", "build": "building",
                     "verify": "verifying", "test": "testing", "review": "reviewing", "ship": "shipping", "fix": "fixing",
                     "design": "designing", "research": "researching", "evidence": "gathering evidence", "write": "writing"]
        return (doing[p.lowercased()] ?? p).uppercased()
    }

    // MARK: Nothing running

    /// The sessions Home's left card is about: at work or waiting on you.
    /// An idle terminal session, or one that finished, is not running: with
    /// only those, Home shows the quiet day and Up next offers what to start.
    nonisolated static func running(_ sessions: [AgentTask]) -> [AgentTask] {
        sessions.filter { $0.state.isProcessing }
    }

    /// What a Start pressed in the notch came to (`RunController.start` says
    /// nothing back): its run opening, the gate's question (the window's
    /// sheet), a refusal and why, or a wait for a free slot in its project.
    enum StartOutcome: Equatable, Sendable {
        case started, asks, refused(String), queued
    }

    nonisolated static func startOutcome(_ id: UUID, gateAsks: UUID?, error: (task: UUID, message: String)?,
                                         queued: [UUID]) -> StartOutcome {
        if gateAsks == id { return .asks }
        if let error, error.task == id { return .refused(error.message) }
        if queued.contains(id) { return .queued }
        return .started
    }

    /// The day, as three numbers.
    struct Day: Equatable, Sendable {
        var shipped: Int
        var focusedMinutes: Int
        var spentUSD: Double
        /// "Usage pane charts finished 5 m ago".
        var last: String?
    }

    /// Shipped is a ticket done today that an agent ran or a pull request carried.
    nonisolated static func day(board: Board, today: String, focusedMinutes: Int, spentUSD: Double,
                                lastFinished: IslandState.FinishedSession?, now: Date = Date(), calendar: Calendar = .current) -> Day {
        let shipped = board.tasks.filter { t in
            guard let done = t.completedAt, BoardLogic.dayKey(done, calendar: calendar) == today else { return false }
            return !t.runs.isEmpty || t.pullRequest != nil
        }
        let last = lastFinished.map { "\($0.name) finished " + (now.timeIntervalSince($0.at) < 60 ? "just now" : Inbox.span(now.timeIntervalSince($0.at)) + " ago") }
        return Day(shipped: shipped.count, focusedMinutes: focusedMinutes, spentUSD: spentUSD, last: last)
    }

    /// "All quiet. Two shipped today.", or "All quiet." with none.
    nonisolated static func quietLine(shipped: Int) -> String {
        guard shipped > 0 else { return "All quiet." }
        let f = NumberFormatter()
        f.numberStyle = .spellOut
        f.locale = Locale(identifier: "en")
        let n = shipped <= 10 ? (f.string(from: NSNumber(value: shipped)) ?? "\(shipped)").capitalized : "\(shipped)"
        return "All quiet. \(n) shipped today."
    }

    /// "$8.40".
    nonisolated static func dollars(_ usd: Double) -> String { String(format: "$%.2f", usd) }

    /// What Up next offers to start when nothing runs: the most pressing
    /// ticket in Intake the machine lets start (priority first, then the board's order).
    nonisolated static func readyTicket(board: Board, canStart: (BoardTask) -> Bool) -> BoardTask? {
        board.tasks.filter { !$0.isDone && BoardLogic.stage(of: $0) == .intake && canStart($0) }
            .min { a, b in
                a.effectivePriority.bars != b.effectivePriority.bars ? a.effectivePriority.bars > b.effectivePriority.bars : (a.order, a.number) < (b.order, b.number)
            }
    }
}
