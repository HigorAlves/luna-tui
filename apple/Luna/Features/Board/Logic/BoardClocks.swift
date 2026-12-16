import Foundation

/// The ticket's clocks (SLA), as the Luna UI Study's Clocks and budgets page
/// draws them: computed when shown, never stored. The stage's start time
/// (`BoardTask.stageSince`) and the run's waiting time (`BoardRun.waitingSince`)
/// are enough; nothing ticks between moves. `PlanClock`'s one timer is set to
/// the next clock to turn (`nextTurn`), so a view redraws then.
enum BoardClocks {
    struct Clock: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case waiting, stage(BoardStage), createdToDone, due }
        enum Tone: Equatable, Sendable { case plain, warn, over }
        let kind: Kind
        /// Seconds so far; nil when it isn't running ("not running").
        let elapsed: TimeInterval?
        /// The limit in seconds; nil when it has none.
        let limit: TimeInterval?

        var fraction: Double {
            guard let elapsed, let limit, limit > 0 else { return 0 }
            return elapsed / limit
        }

        /// Amber from 80 %, red past it.
        var tone: Tone {
            guard elapsed != nil, limit != nil else { return .plain }
            return fraction >= 1 ? .over : fraction >= 0.8 ? .warn : .plain
        }

        var label: String {
            switch kind {
            case .waiting: "Waiting on you"
            case .stage(let s): s.name
            case .createdToDone: "Created → done"
            case .due: "Due"
            }
        }
    }

    /// When it entered its stage: recorded, else its last move, else when it was made.
    nonisolated static func stageSince(_ task: BoardTask) -> Date {
        if let s = task.stageSince { return s }
        if let moved = task.activity.last(where: { $0.what.hasPrefix("moved ") }) { return moved.at }
        return task.createdAt
    }

    /// The ticket's clocks as the machine counts them (its SLA settings, per project): the waiting gate
    /// while a gate is open, the stage, created → done, and the Jira due date. Each is missing while its condition doesn't hold.
    nonisolated static func clocks(_ task: BoardTask, now: Date = Date()) -> [Clock] {
        (task.machine?.clocks ?? []).map { c in
            let kind: Clock.Kind = switch c.kind {
            case .gate: .waiting
            case .stage: .stage(BoardLogic.stage(of: task))
            case .cycle: .createdToDone
            case .due: .due
            }
            return Clock(kind: kind, elapsed: c.since.map { now.timeIntervalSince($0) }, limit: c.limit > 0 ? c.limit : nil)
        }
    }

    /// The one clock a card shows: the waiting gate while it waits, else a stage running long (from 80 %).
    nonisolated static func cardClock(_ task: BoardTask, now: Date = Date()) -> Clock? {
        let all = clocks(task, now: now)
        if let w = all.first(where: { $0.kind == .waiting }), w.limit != nil { return w }
        return all.first { if case .stage = $0.kind { $0.tone != .plain } else { false } }
    }

    /// "52m of 1h", "over by 1h 10m", "3h 20m of 4h", "not running", "1d 5h of 3d".
    nonisolated static func text(_ c: Clock, prefix: Bool = false) -> String {
        guard let elapsed = c.elapsed else { return "not running" }
        let head = prefix && { if case .stage = c.kind { true } else { false } }() ? "\(c.label) " : ""
        guard let limit = c.limit else { return head + span(elapsed) }
        if elapsed >= limit { return head + "over by \(span(elapsed - limit))" }
        return head + "\(span(elapsed)) of \(span(limit))"
    }

    /// A length as the board writes it: "52m", "3h 20m", "1d 5h".
    nonisolated static func span(_ t: TimeInterval) -> String {
        let m = max(0, Int(t / 60))
        if m >= 1440 {
            let d = m / 1440, h = (m % 1440) / 60
            return h > 0 ? "\(d)d \(h)h" : "\(d)d"
        }
        return BoardLogic.duration(minutes: m)
    }

    /// The next moment any open ticket's clock turns (80 % or past it): `PlanClock` wakes then to redraw.
    nonisolated static func nextTurn(board: Board, now: Date = Date()) -> Date? {
        var soonest: Date?
        for t in board.tasks where !t.isDone {
            for c in clocks(t, now: now) {
                guard let elapsed = c.elapsed, let limit = c.limit else { continue }
                for mark in [0.8, 1.0] where elapsed < limit * mark {
                    let at = now.addingTimeInterval(limit * mark - elapsed)
                    if soonest.map({ at < $0 }) ?? true { soonest = at }
                    break
                }
            }
        }
        return soonest
    }
}

/// What the agents of this Mac's sessions spent, against a project's month (the machine's
/// budget: Settings → Machine → Budgets). Costs come from what each CLI reports at a turn's end
/// (`BoardRun.spend`). A budget holds a Start; the machine's own tickets are held by the machine.
enum BoardBudget {
    struct Line: Equatable, Sendable {
        let spent: Double
        let limit: Double
        var fraction: Double { limit > 0 ? spent / limit : 0 }
        var over: Bool { limit > 0 && spent >= limit }
    }

    /// Every turn's spend on the board, with its ticket.
    nonisolated static func entries(_ board: Board) -> [(task: BoardTask, spend: BoardSpend)] {
        board.tasks.flatMap { t in t.runs.flatMap { r in r.spend.map { (t, $0) } } }
    }

    nonisolated static func spent(_ task: BoardTask) -> Double { task.runs.reduce(0) { $0 + $1.costUSD } }

    /// This month's for a project; nil with no month budget.
    nonisolated static func month(_ project: BoardProject, board: Board, now: Date = Date(), calendar: Calendar = .current) -> Line? {
        guard let limit = project.monthBudgetUSD, limit > 0 else { return nil }
        let spent = entries(board).filter { $0.task.projectId == project.id && calendar.isDate($0.spend.at, equalTo: now, toGranularity: .month) }
            .reduce(0) { $0 + $1.spend.usd }
        return Line(spent: spent, limit: limit)
    }

    /// Why a session of this Mac can't start on this ticket now, or nil: its project's month is spent.
    nonisolated static func refusal(_ task: BoardTask, board: Board, now: Date = Date()) -> String? {
        if let p = board.project(task.projectId), let m = month(p, board: board, now: now), m.over {
            return "\(p.name)'s budget for the month is spent: \(money(m.spent)) of \(money(m.limit)). Raise it in Settings → Harness → Budgets."
        }
        return nil
    }

    /// "$8.40", "$10".
    nonisolated static func money(_ v: Double) -> String {
        v == v.rounded() && v >= 1 ? String(format: "$%.0f", v) : String(format: "$%.2f", v)
    }
}
