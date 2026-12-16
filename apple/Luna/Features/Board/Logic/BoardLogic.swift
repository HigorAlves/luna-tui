import Foundation
import CryptoKit

/// The board's decisions, pure: which column a card is in, where a move
/// lands, what rollover and a recurrence do, what a card says. Views and the
/// store call these; tests pin them.
enum BoardLogic {
    // MARK: - Naming

    /// The card prefix from the folder's name: its first word's letters, up to five, uppercased.
    nonisolated static func prefix(forFolder name: String) -> String {
        let word = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first.map(String.init) ?? "TASK"
        let letters = word.filter(\.isLetter)
        let base = letters.isEmpty ? word : letters
        return String(base.prefix(5)).uppercased()
    }

    nonisolated static func displayId(prefix: String, number: Int) -> String { "\(prefix)-\(number)" }

    /// A task's focus log with `seconds` added to `day`, the 30 newest days kept.
    nonisolated static func logFocus(_ seconds: Int, on day: String, in log: [String: Int], keep: Int = 30) -> [String: Int] {
        var next = log
        next[day, default: 0] += max(0, seconds)
        let kept = Set(next.keys.sorted().suffix(keep))
        return next.filter { kept.contains($0.key) }
    }

    // MARK: - Days

    /// `yyyy-MM-dd` in `calendar`, the shape focus history keys days by.
    nonisolated static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// The day's start, or nil for a key that is not a day.
    nonisolated static func date(ofDay key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    nonisolated static func day(_ key: String, plus n: Int, calendar: Calendar = .current) -> String {
        guard let d = date(ofDay: key, calendar: calendar), let moved = calendar.date(byAdding: .day, value: n, to: d) else { return key }
        return dayKey(moved, calendar: calendar)
    }

    /// Whole days from `a` to `b`.
    nonisolated static func days(from a: String, to b: String, calendar: Calendar = .current) -> Int {
        guard let da = date(ofDay: a, calendar: calendar), let db = date(ofDay: b, calendar: calendar) else { return 0 }
        return calendar.dateComponents([.day], from: da, to: db).day ?? 0
    }

    nonisolated static func weekday(of key: String, calendar: Calendar = .current) -> Int {
        guard let d = date(ofDay: key, calendar: calendar) else { return 1 }
        return calendar.component(.weekday, from: d)
    }

    // MARK: - Which stage

    /// The stage a card is in: Done when it is done.
    nonisolated static func stage(of task: BoardTask) -> BoardStage {
        task.isDone ? .done : BoardStage(rawValue: task.columnId) ?? .intake
    }

    /// The cards a stage shows, in its order.
    nonisolated static func tasks(in stage: BoardStage, of board: Board) -> [BoardTask] {
        board.tasks.filter { Self.stage(of: $0) == stage }
            .sorted { ($0.order, $0.number) < ($1.order, $1.number) }
    }

    /// What a card becomes when put on a day: its status stays; another day drops its time.
    nonisolated static func scheduling(_ task: BoardTask, on day: String?) -> BoardTask {
        var t = task
        if t.day != day { t.startMinute = nil; t.rolledCount = 0 }
        t.day = day
        return t
    }

    /// The order a new card takes at the end of a column.
    nonisolated static func nextOrder(in stage: BoardStage, of board: Board) -> Double {
        (tasks(in: stage, of: board).last?.order ?? 0) + 1
    }

    /// A stage's cards in your order after `moving` is dropped before `before` (nil = at the end). Dropped on
    /// itself it stays. With priority leading (`among` the board's cards) a card moves only among its own level:
    /// dropped by a card of another level, it keeps its priority and goes to its level's end.
    nonisolated static func arranged(_ ids: [UUID], moving: UUID, before: UUID?, among tasks: [BoardTask]? = nil) -> [UUID] {
        if before == moving { return ids }
        var rest = ids.filter { $0 != moving }
        var target = before
        if let tasks, let target0 = before,
           tasks.first(where: { $0.id == moving })?.effectivePriority != tasks.first(where: { $0.id == target0 })?.effectivePriority { target = nil }
        guard let target, let at = rest.firstIndex(of: target) else { return rest + [moving] }
        rest.insert(moving, at: at)
        return rest
    }

    // MARK: - Days

    /// A day's cards, in the order they were put there; late ones show on today.
    nonisolated static func tasks(onDay day: String, of board: Board, today: String) -> [BoardTask] {
        board.tasks.filter { t in
            guard let d = t.day else { return false }
            return d == day || (day == today && d < today && !t.isDone)
        }
        .sorted { a, b in
            if a.isDone != b.isDone { return !a.isDone }
            return (a.dayOrder ?? a.order, a.number) < (b.dayOrder ?? b.order, b.number)
        }
    }

    /// The order between two neighbours: before `before` (nil = at the end).
    nonisolated static func order(between rows: [BoardTask], dropping before: UUID?) -> Double {
        guard let before, let idx = rows.firstIndex(where: { $0.id == before }) else { return (rows.last?.order ?? 0) + 1 }
        let after = rows[idx].order
        let prior = idx > 0 ? rows[idx - 1].order : after - 2
        return (prior + after) / 2
    }

    /// The order a card takes on a day when dropped before `before`.
    nonisolated static func dayOrder(dropping taskId: UUID, before: UUID?, on day: String, of board: Board, today: String) -> Double {
        let rows = tasks(onDay: day, of: board, today: today).filter { $0.id != taskId }.map { t -> BoardTask in
            var c = t; c.order = t.dayOrder ?? t.order; return c
        }
        return order(between: rows, dropping: before)
    }

    // MARK: - Capacity

    /// Estimated minutes of the cards, done ones included, leaving out labels
    /// that do not fill the workday.
    nonisolated static func plannedMinutes(_ tasks: [BoardTask], labels: [BoardLabel] = []) -> Int {
        let excluded = Set(labels.filter(\.excludedFromCapacity).map { $0.name.lowercased() })
        return tasks.filter { t in !t.labels.contains { excluded.contains($0.lowercased()) } }
            .reduce(0) { $0 + ($1.estimateMinutes ?? 0) }
    }

    /// How long a card's block is on the timeline: its estimate, else half
    /// an hour, never thinner than a quarter hour or the board's grid. The
    /// list, the blocks and a drop's preview all ask here.
    nonisolated static func blockMinutes(_ estimate: Int?, snap: Int = 15) -> Int {
        max(max(15, snap), estimate ?? 30)
    }

    /// "3h 10m", "45m", "2h".
    nonisolated static func duration(minutes m: Int) -> String {
        let m = max(0, m)
        if m < 60 { return "\(m)m" }
        return m % 60 == 0 ? "\(m / 60)h" : "\(m / 60)h \(String(format: "%02d", m % 60))m"
    }

    /// A day's meter: what is planned, against the workday.
    struct Capacity: Equatable, Sendable {
        var planned: Int
        var limit: Int
        var over: Bool { limit > 0 && planned > limit }
        var fraction: Double { limit > 0 ? min(1, Double(planned) / Double(limit)) : 0 }
        var line: String { limit > 0 ? "\(BoardLogic.duration(minutes: planned)) of \(BoardLogic.duration(minutes: limit))" : BoardLogic.duration(minutes: planned) }
    }

    nonisolated static func capacity(of tasks: [BoardTask], board: Board) -> Capacity {
        Capacity(planned: plannedMinutes(tasks, labels: board.labels), limit: board.settings.workdayMinutes)
    }

    // MARK: - Moves and runs

    /// Why a card can't go to a stage, in the machine's words; nil when it can, or when it is there.
    /// The machine's `moves` decide: a drop is legal only where one says allowed.
    nonisolated static func moveRefusal(_ task: BoardTask, to target: BoardStage, in board: Board) -> String? {
        guard stage(of: task) != target else { return nil }
        if let why = board.machine?.readOnly { return why }
        guard let facts = task.machine else { return "The Harness doesn't have this ticket yet." }
        guard let move = facts.moves.first(where: { $0.to == target }) else { return "The Harness didn't say whether it may move there." }
        return move.allowed ? nil : move.reason ?? "The Harness doesn't allow that move."
    }

    /// The stages a card can go to now, its own included: what Move to lists.
    nonisolated static func reachable(_ task: BoardTask, in board: Board) -> [BoardStage] {
        BoardStage.allCases.filter { stage(of: task) == $0 || moveRefusal(task, to: $0, in: board) == nil }
    }

    /// The target column's header while a card is dragged over it: what the drop does (the machine's
    /// sentence), or why it can't.
    nonisolated static func dropLine(_ task: BoardTask, to target: BoardStage, in board: Board) -> String? {
        let from = stage(of: task)
        guard from != target else { return nil }
        let why = moveRefusal(task, to: target, in: board) ?? task.machine?.moves.first { $0.to == target }?.confirm
        return "\(from.name) → \(target.name)" + (why.map { " · \($0)" } ?? "")
    }

    /// Approve is yours, answered in the ticket: the machine's `approve` action is allowed. Never an agent.
    nonisolated static func canApprove(_ task: BoardTask) -> Bool { task.machine?.action("approve")?.allowed == true }

    /// Triage is done: the plan waits for your Approve.
    nonisolated static func readyForApproval(_ task: BoardTask) -> Bool { canApprove(task) }

    /// The newest run's state as the ticket shows it. A held approval or
    /// question is waiting on you whatever the harness last said; a session
    /// that ended or failed ends the run.
    nonisolated static func runState(reported: RunState?, session: AgentStatus?) -> RunState? {
        switch session {
        case .approval?, .question?: return .waitingOnYou
        case .failed?: return .failed
        case .ended?: return reported == .done ? .done : (reported == .failed ? .failed : .stopped)
        case .working?, .starting?:
            // A harness may say it waits on you mid-turn, just before it ends
            // the turn; a new turn starting clears it (`RunController`).
            return reported ?? .working
        case .idle?: return reported ?? .working
        case nil: return reported
        }
    }

    /// Whether the ticket wears the frame.
    nonisolated static func isWaitingOnYou(_ state: RunState?) -> Bool { state == .waitingOnYou || state == .blocked }

    /// A run that is over takes no more replies; any other one does.
    nonisolated static func isOpen(_ state: RunState?) -> Bool {
        switch state {
        case .done?, .failed?, .stopped?: false
        default: true
        }
    }

    // MARK: - What a card says

    /// The first prompt: the title, the kind and how to work it, the description, the acceptance criteria, the subtasks.
    nonisolated static func briefPrompt(for task: BoardTask) -> String {
        var parts = [task.title]
        if let guidance = task.kind.guidance { parts.append("Type: \(task.kind.label). \(guidance)") }
        let brief = task.brief.trimmingCharacters(in: .whitespacesAndNewlines)
        if !brief.isEmpty { parts.append(brief) }
        if !task.acceptance.isEmpty { parts.append("Acceptance:\n" + checks(task.acceptance)) }
        if !task.checklist.isEmpty { parts.append((task.acceptance.isEmpty ? "Acceptance:\n" : "Subtasks:\n") + checks(task.checklist)) }
        return parts.joined(separator: "\n\n")
    }

    /// A Markdown checklist: "- [x] done", "- [ ] not yet".
    nonisolated static func checks(_ items: [BoardCheck]) -> String {
        items.map { "- [\($0.done ? "x" : " ")] \($0.text)" }.joined(separator: "\n")
    }

    /// The live row under the title: "Claude Code · Editing Foo.swift" while it
    /// works, the reply's first line once the turn ended.
    nonisolated static func runLine(kind: AgentKind, status: AgentStatus?, lastStep: String?, approval: String?, idleSince: Date?,
                                    reply: String? = nil, now: Date = Date()) -> String {
        guard let status else { return "\(kind.displayName) · not started" }
        let what: String = switch status {
        case .starting:  "starting"
        case .working:   lastStep ?? "working"
        case .approval:  "wants to \(approval ?? "do something")"
        case .question:  "has a question"
        case .idle:      firstLine(reply) ?? "turn ended\(idleSince.map { " \(ago($0, now: now))" } ?? "")"
        case .ended:     "session ended"
        case .failed:    "failed"
        }
        return "\(kind.displayName) · \(what)"
    }

    /// The reply's first non-empty line, trimmed of markdown marks, cut at 80.
    nonisolated static func firstLine(_ text: String?) -> String? {
        guard let text else { return nil }
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            while let f = line.first, "#*>-`".contains(f) { line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces) }
            line = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            if !line.isEmpty { return line.count > 80 ? String(line.prefix(79)) + "…" : line }
        }
        return nil
    }

    nonisolated static func ago(_ d: Date, now: Date) -> String {
        let m = Int(now.timeIntervalSince(d) / 60)
        return m < 1 ? "just now" : m < 60 ? "\(m) min ago" : m < 1440 ? "\(m / 60) h ago" : "\(m / 1440) d ago"
    }

    /// Only a working agent turns the card's border.
    nonisolated static func bandTurns(_ status: AgentStatus?) -> Bool {
        status == .working || status == .starting
    }

    /// The PR chip: "#10 · +412 −36" and which colour it takes.
    enum Tone: Equatable { case good, bad, neutral }
    nonisolated static func prChip(_ pr: BoardPullRequest) -> (text: String, symbol: String, tone: Tone) {
        let counts = pr.additions + pr.deletions > 0 ? " · +\(pr.additions) −\(pr.deletions)" : ""
        switch pr.state {
        case .merged: return ("#\(pr.number) · merged", "arrow.triangle.merge", .good)
        case .closed: return ("#\(pr.number) · closed", "xmark.circle", .neutral)
        case .draft:  return ("#\(pr.number) · draft", "arrow.triangle.pull", .neutral)
        case .open:
            switch pr.checks {
            case .passing: return ("#\(pr.number)\(counts)", "checkmark.circle.fill", .good)
            case .failing: return ("#\(pr.number) · checks failed", "xmark.circle.fill", .bad)
            case .running: return ("#\(pr.number) · checks running", "circle.dotted", .neutral)
            case .none:    return ("#\(pr.number)\(counts)", "arrow.triangle.pull", .neutral)
            }
        }
    }

    // MARK: - What shows

    /// Done cards fade out of the column after the window.
    nonisolated static func showsInDone(_ task: BoardTask, window: BoardViewOptions.DoneWindow, now: Date = Date()) -> Bool {
        switch window {
        case .all:  true
        case .none: false
        case .week: now.timeIntervalSince(task.completedAt ?? task.updatedAt) < 7 * 86400
        }
    }

    /// What the board shows, as the study's filter bar sets it: several values
    /// per category (any of them), every category at once (all of them).
    struct Filter: Codable, Equatable, Sendable {
        enum Run: String, Codable, CaseIterable, Sendable { case running, waiting, hasRun, never }
        enum Due: String, Codable, CaseIterable, Sendable { case overdue, soon, none }

        var query = ""
        var projects: Set<UUID> = []
        var stages: Set<String> = []
        var kinds: Set<BoardTaskKind> = []
        var priorities: Set<BoardPriority> = []
        var labels: Set<String> = []
        var agents: Set<AgentKind> = []
        var runs: Set<Run> = []
        var dues: Set<Due> = []
        /// The sidebar view it came from: shown as one token; changing a token leaves the view.
        var view: String? = nil

        init(query: String = "", project: UUID? = nil) {
            self.query = query
            self.project = project
        }

        /// A saved view is read on every Mac, by every Luna: a key it lacks
        /// takes its default and a value it doesn't know (a kind or agent from
        /// a newer Luna) is left out, so one view never fails the rest.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func strings(_ key: CodingKeys) -> [String] { (try? c.decodeIfPresent([String].self, forKey: key)) ?? [] }
            query = (try? c.decodeIfPresent(String.self, forKey: .query)) ?? ""
            projects = Set(strings(.projects).compactMap(UUID.init(uuidString:)))
            stages = Set(strings(.stages))
            kinds = Set(strings(.kinds).compactMap(BoardTaskKind.init(rawValue:)))
            priorities = Set(strings(.priorities).compactMap(BoardPriority.init(rawValue:)))
            labels = Set(strings(.labels))
            agents = Set(strings(.agents).compactMap(AgentKind.init(rawValue:)))
            runs = Set(strings(.runs).compactMap(Run.init(rawValue:)))
            dues = Set(strings(.dues).compactMap(Due.init(rawValue:)))
            view = try? c.decodeIfPresent(String.self, forKey: .view)
        }

        /// The one project the sidebar picked, when exactly one is.
        var project: UUID? { get { projects.count == 1 ? projects.first : nil } set { projects = newValue.map { [$0] } ?? [] } }

        var isEmpty: Bool { self == Filter() }
        /// The filter with the query kept and nothing else: what Clear leaves.
        var cleared: Filter { Filter(query: query) }
        /// How many categories it narrows: the Filter chip's count.
        var activeCount: Int {
            [!projects.isEmpty, !stages.isEmpty, !kinds.isEmpty, !priorities.isEmpty, !labels.isEmpty,
             !agents.isEmpty, !runs.isEmpty, !dues.isEmpty].filter { $0 }.count
        }
    }

    /// The cards the filter keeps. `waiting` says which have an approval or
    /// question pending, `running` which have an agent at work. The query
    /// reads titles, notes, subtasks, labels and ticket ids.
    nonisolated static func filtered(_ tasks: [BoardTask], board: Board, filter: Filter, waiting: Set<UUID> = [], running: Set<UUID> = [],
                                     now: Date = Date()) -> [BoardTask] {
        let q = filter.query.trimmingCharacters(in: .whitespaces).lowercased()
        return tasks.filter { matches($0, board: board, filter: filter, query: q, waiting: waiting, running: running, now: now) }
    }

    nonisolated static func matches(_ t: BoardTask, board: Board, filter: Filter, waiting: Set<UUID> = [], running: Set<UUID> = [],
                                    now: Date = Date()) -> Bool {
        matches(t, board: board, filter: filter, query: filter.query.trimmingCharacters(in: .whitespaces).lowercased(),
                waiting: waiting, running: running, now: now)
    }

    /// `matches` with the query already trimmed and lowered: read once for a whole list.
    nonisolated static func matches(_ t: BoardTask, board: Board, filter: Filter, query q: String, waiting: Set<UUID>, running: Set<UUID>,
                                    now: Date) -> Bool {
        if !q.isEmpty {
            let id = board.displayId(of: t)?.lowercased() ?? ""
            let hit = t.title.lowercased().contains(q) || t.brief.lowercased().contains(q) || id.contains(q)
                || t.labels.contains(where: { $0.lowercased().contains(q) }) || t.checklist.contains(where: { $0.text.lowercased().contains(q) })
            if !hit { return false }
        }
        if !filter.kinds.isEmpty, !filter.kinds.contains(t.kind) { return false }
        if !filter.agents.isEmpty, !filter.agents.contains(t.agent) { return false }
        if !filter.priorities.isEmpty, !filter.priorities.contains(t.effectivePriority) { return false }
        if !filter.labels.isEmpty, !t.labels.contains(where: { filter.labels.contains($0) }) { return false }
        if !filter.projects.isEmpty, !(t.projectId.map { filter.projects.contains($0) } ?? false) { return false }
        // A project switched off on the Harness: its tickets only when it is picked.
        if filter.projects.isEmpty, let p = t.projectId, board.projects.contains(where: { $0.id == p && $0.paused }) { return false }
        if !filter.stages.isEmpty, !filter.stages.contains(stage(of: t).rawValue) { return false }
        if !filter.runs.isEmpty {
            let hit = filter.runs.contains { r in
                switch r {
                case .running: running.contains(t.id)
                case .waiting: waiting.contains(t.id)
                case .hasRun: !t.runs.isEmpty
                case .never: t.runs.isEmpty
                }
            }
            if !hit { return false }
        }
        if !filter.dues.isEmpty {
            let hit = filter.dues.contains { d in
                switch d {
                case .overdue: t.dueAt.map { !t.isDone && $0 < now } ?? false
                // Within three days and not yet past: Overdue is its own option.
                case .soon: t.dueAt.map { !t.isDone && (0..<3 * 86400).contains($0.timeIntervalSince(now)) } ?? false
                case .none: t.dueAt == nil
                }
            }
            if !hit { return false }
        }
        return true
    }

    /// "2 hidden by filters", or nil when nothing is.
    nonisolated static func hiddenLine(total: Int, shown: Int) -> String? {
        let n = total - shown
        return n > 0 ? "\(n) hidden by filters" : nil
    }

    /// Cards sorted for a column by the view's order.
    nonisolated static func sorted(_ tasks: [BoardTask], by order: BoardViewOptions.Order) -> [BoardTask] {
        switch order {
        case .priorityFirst: tasks.sorted { ($1.effectivePriority.bars, $0.order, $0.number) < ($0.effectivePriority.bars, $1.order, $1.number) }
        case .manual:   tasks.sorted { ($0.order, $0.number) < ($1.order, $1.number) }
        case .updated:  tasks.sorted { $0.updatedAt > $1.updatedAt }
        case .priority: tasks.sorted { ($1.effectivePriority.bars, $0.number) < ($0.effectivePriority.bars, $1.number) }
        case .created:  tasks.sorted { $0.createdAt > $1.createdAt }
        }
    }

    /// The "due" chip: "Due today", "Due Wed", "Overdue". Shown three days out.
    nonisolated static func dueChip(_ due: Date, now: Date = Date(), calendar: Calendar = .current) -> (text: String, late: Bool)? {
        let today = dayKey(now, calendar: calendar), day = dayKey(due, calendar: calendar)
        let n = days(from: today, to: day, calendar: calendar)
        if due < now && n <= 0 { return (n == 0 ? "Due today" : "Overdue", true) }
        if n == 0 { return ("Due today", true) }
        if n == 1 { return ("Due tomorrow", false) }
        guard n <= 3 else { return nil }
        let f = DateFormatter()
        f.calendar = calendar
        f.setLocalizedDateFormatFromTemplate("EEE")
        return ("Due \(f.string(from: due))", false)
    }
}
