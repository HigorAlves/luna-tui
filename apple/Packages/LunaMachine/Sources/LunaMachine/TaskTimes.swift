import Foundation

/// Times as the task screens say them: spans and clocks, the journey's steps, where the time went. Pure.
public enum TaskTimes {
    /// The two largest units: "28m", "6h 25m", "18h", "1d 1h", "2d". Under a minute: "<1m".
    public static func span(_ ms: Int) -> String {
        let minutes = ms / 60_000
        if minutes < 1 { return "<1m" }
        let days = minutes / 1440, hours = minutes % 1440 / 60, mins = minutes % 60
        if days > 0 { return hours > 0 ? "\(days)d \(hours)h" : "\(days)d" }
        if hours > 0 { return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h" }
        return "\(mins)m"
    }

    public static func date(_ iso: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: iso) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: iso)
    }

    private static func text(_ iso: String, _ format: String, _ calendar: Calendar) -> String? {
        guard let d = date(iso) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = format
        return f.string(from: d)
    }

    /// "09:12".
    public static func hour(_ iso: String, calendar: Calendar = .current) -> String? { text(iso, "HH:mm", calendar) }
    /// "Tue 09:12".
    public static func day(_ iso: String, calendar: Calendar = .current) -> String? { text(iso, "EEE HH:mm", calendar) }

    /// "Tue 09:12 → 09:40": the day of the end is said only when it is another; no end is "→ now".
    public static func range(_ start: String, _ end: String?, calendar: Calendar = .current) -> String? {
        guard let from = day(start, calendar: calendar) else { return nil }
        guard let end, let to = day(end, calendar: calendar) else { return "\(from) → now" }
        guard let a = date(start), let b = date(end), calendar.isDate(a, inSameDayAs: b), let hour = hour(end, calendar: calendar) else { return "\(from) → \(to)" }
        return "\(from) → \(hour)"
    }
}

/// The journey strip: the machine's eight stages, how long each took, which one is now.
public enum TaskJourney {
    public static let stages = ["Intake", "Triage", "Plan", "Build", "Verify", "Evidence", "Ship", "Done"]

    public struct Step: Equatable, Sendable, Identifiable {
        public enum State: Sendable { case done, now, next }
        public let stage: String
        public let state: State
        /// "28m", "18m · now"; nil for a stage not reached, or reached without a time.
        public let time: String?
        public var id: String { stage }
    }

    /// From the stages the machine says it went through; without them, from the column.
    public static func steps(_ timeline: TaskTimeline?, column: MachineColumn) -> [Step] {
        guard let timeline, !timeline.stages.isEmpty else {
            let at = stages.firstIndex(of: column.rawValue)
            return stages.enumerated().map { i, stage in
                guard let at else { return Step(stage: stage, state: .next, time: nil) }
                return Step(stage: stage, state: i < at ? .done : i == at ? .now : .next, time: nil)
            }
        }
        let reached = timeline.stages
        let last = stages.lastIndex { name in reached.contains { $0.stage == name } } ?? 0
        let current = reached.last { $0.current }?.stage
        return stages.enumerated().map { i, stage in
            let rows = reached.filter { $0.stage == stage }
            let ms = rows.reduce(0) { $0 + $1.durationMs }
            if current == stage { return Step(stage: stage, state: .now, time: TaskTimes.span(ms) + " · now") }
            if !rows.isEmpty { return Step(stage: stage, state: .done, time: TaskTimes.span(ms)) }
            // Skipped, though the journey went past it (a fast lane): done, with no time of its own.
            return Step(stage: stage, state: i < last ? .done : .next, time: nil)
        }
    }
}

/// "Where the time went": the four parts of the wall clock and each stage's share.
public struct TaskTimeWent: Equatable, Sendable {
    public enum Kind: Sendable { case agents, onYou, waitingForStart, notTriaged }
    public struct Part: Equatable, Sendable {
        public let kind: Kind
        public let ms: Int
        public let share: Double
        public var time: String { TaskTimes.span(ms) }
    }
    public struct StageRow: Equatable, Sendable {
        public let stage: String
        public let ms: Int
        public let waitingOnYouMs: Int
        /// Of the longest stage.
        public let share: Double
        public var time: String { TaskTimes.span(ms) }
    }

    public let parts: [Part]
    public let wall: String

    public init(_ totals: TaskTimeline.Totals) {
        let all: [(Kind, Int)] = [(.agents, totals.agentsMs), (.onYou, totals.onYouMs), (.waitingForStart, totals.waitingForStartMs), (.notTriaged, totals.notTriagedMs)]
        let sum = max(1, all.reduce(0) { $0 + $1.1 })
        parts = all.filter { $0.1 > 0 }.map { Part(kind: $0.0, ms: $0.1, share: Double($0.1) / Double(sum)) }
        wall = TaskTimes.span(totals.wallMs)
    }

    /// Each stage once, in the journey's order, with what it took in all its passes.
    public static func byStage(_ timeline: TaskTimeline) -> [StageRow] {
        let rows = TaskJourney.stages.compactMap { name -> (String, Int, Int)? in
            let passes = timeline.stages.filter { $0.stage == name }
            return passes.isEmpty ? nil : (name, passes.reduce(0) { $0 + $1.durationMs }, passes.reduce(0) { $0 + $1.waitingOnYouMs })
        }
        let longest = max(1, rows.map(\.1).max() ?? 1)
        return rows.map { StageRow(stage: $0.0, ms: $0.1, waitingOnYouMs: $0.2, share: Double($0.1) / Double(longest)) }
    }
}

/// One line of the rail's Clocks: the machine's own SLA counted against now.
public struct TaskClockLine: Equatable, Sendable {
    public enum Tone: Sendable { case plain, warn, over }
    public let label: String
    public let value: String
    public let tone: Tone
}

public enum TaskClocks {
    /// "In Build 18m of 4h" (the stage's clock), "Waiting on you 6h of 1d" (the gate's), "Created → done 1d 1h of 3d" (the cycle's).
    /// Computed as shown, never ticked; grey under 80 % of the target, amber from it, red past it.
    public static func lines(_ ticket: MachineTicket, stage: String?, now: Date) -> [TaskClockLine] {
        guard let sla = ticket.card.clocks else { return [] }
        func line(_ label: String, _ clock: TicketCard.Clocks.Clock?, since: Date?, until: Date = now) -> TaskClockLine? {
            guard let clock, let since else { return nil }
            let elapsed = max(0, until.timeIntervalSince(since)), target = clock.targetSecs
            let tone: TaskClockLine.Tone = elapsed >= target ? .over : elapsed >= target * 0.8 ? .warn : .plain
            return TaskClockLine(label: label, value: "\(TaskTimes.span(Int(elapsed * 1000))) of \(TaskTimes.span(Int(target * 1000)))", tone: tone)
        }
        let created = ticket.createdAt.flatMap(TaskTimes.date)
        let ended = ticket.card.completedAt.flatMap(TaskTimes.date)
        return [line(stage.map { "In \($0)" } ?? "In stage", sla.stage, since: sla.stage?.since.flatMap(TaskTimes.date)),
                line("Waiting on you", sla.gate, since: sla.gate?.since.flatMap(TaskTimes.date)),
                line("Created → done", sla.cycle, since: created, until: ended ?? now)].compactMap { $0 }
    }
}

/// What the live-run card and the rail's Agent block say about who runs a ticket and on what.
public enum TaskRunWords {
    /// "Claude Code" for `claude:opus`, "Codex", "Apple Intelligence"; another engine by its own id.
    public static func engineName(_ engine: String?) -> String? {
        guard let engine else { return nil }
        switch engine.split(separator: ":").first.map(String.init) ?? engine {
        case "claude": return "Claude Code"
        case "codex": return "Codex"
        case "apple": return "Apple Intelligence"
        case "openai": return "OpenAI"
        default: return engine
        }
    }

    /// "Opus 5.5" for `claude-opus-5-5`.
    public static func model(_ id: String?) -> String? {
        guard let id else { return nil }
        let parts = id.split(separator: "-").map(String.init).filter { $0 != "claude" }
        guard let name = parts.first(where: { $0.rangeOfCharacter(from: .decimalDigits) == nil }) else { return id }
        let numbers = parts.filter { $0.allSatisfy(\.isNumber) }
        return numbers.isEmpty ? name.capitalized : "\(name.capitalized) \(numbers.joined(separator: "."))"
    }

    /// "$1.42 of $5": what it spent, against its ceiling when it has one.
    public static func spend(_ spent: Double?, _ ceiling: Double?) -> String? {
        guard let spent else { return nil }
        func money(_ n: Double) -> String { n == n.rounded() ? "$\(Int(n))" : "$" + String(format: "%.2f", n) }
        let now = "$" + String(format: "%.2f", spent)
        return ceiling.map { "\(now) of \(money($0))" } ?? now
    }

    /// What the card and the page say a stage does now: only while it runs, and only with words.
    public static func activity(_ ticket: MachineTicket) -> TaskActivity? {
        guard ticket.running, let activity = ticket.activity, !activity.label.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return activity
    }

    /// What the card says a Ship watch waits for: only while it runs.
    public static func shipWait(_ ticket: MachineTicket) -> ShipWait? {
        ticket.running ? ticket.shipWait : nil
    }

    public struct Card: Equatable, Sendable {
        public let lead: String
        public let rest: String?
        public let line: String
        public init(lead: String, rest: String?, line: String) { (self.lead, self.rest, self.line) = (lead, rest, line) }
    }

    /// The card of a ticket a stage or a session works on; nil for one nothing works on.
    public static func card(_ ticket: MachineTicket, _ detail: TicketDetail?, now: Date) -> Card? {
        guard ticket.isUnderWay else { return nil }
        let run = detail?.running
        let who: String
        if let session = ticket.session {
            who = session.agent == .codex ? "Codex" : session.agent == .apple ? "Apple Intelligence" : "Claude Code"
        } else {
            who = engineName(run?.engine) ?? "The Harness"
        }
        let working = ticket.queued && !ticket.running ? "waits for a free slot" : "is working"
        let phase = ticket.buildPhase.map { "phase \($0.n) of \($0.of), \($0.name)" } ?? ticket.session?.stage.map { "in \($0.rawValue)" }
        let since = run?.startedAt.flatMap(TaskTimes.date)
        let took = since.map { TaskTimes.span(Int(max(0, now.timeIntervalSince($0)) * 1000)) }
        let line = [ticket.session?.summary ?? TicketWords.state(ticket.state).sentenceCased, took, spend(ticket.spentUsd ?? ticket.session?.costUsd, ticket.ceilingUsd)].compactMap { $0 }.joined(separator: " · ")
        return Card(lead: "\(who) \(working)", rest: phase, line: line)
    }
}

extension String {
    /// The first letter upper-cased, the rest as it was.
    fileprivate var sentenceCased: String { prefix(1).uppercased() + dropFirst() }
}
