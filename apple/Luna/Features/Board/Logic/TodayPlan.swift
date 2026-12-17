import Foundation

/// Today's decisions, as the Luna UI Study's Today page draws them: the
/// week strip, what is not planned grouped by stage, the day's rows (now,
/// later, earlier, no time) and the band's lines. Pure: computed when shown.
enum TodayPlan {
    /// The days of `day`'s week, Monday first.
    nonisolated static func week(of day: String, calendar: Calendar = .current) -> [String] {
        guard let date = BoardLogic.date(ofDay: day) else { return [day] }
        let fromMonday = (calendar.component(.weekday, from: date) + 5) % 7
        let monday = BoardLogic.day(day, plus: -fromMonday)
        return (0..<7).map { BoardLogic.day(monday, plus: $0) }
    }

    /// Saturday and Sunday, dimmed on the strip.
    nonisolated static func isWeekend(_ day: String, calendar: Calendar = .current) -> Bool {
        guard let date = BoardLogic.date(ofDay: day) else { return false }
        return calendar.isDateInWeekend(date)
    }

    /// "Mon", or "Today".
    nonisolated static func weekday(_ day: String, today: String) -> String {
        day == today ? "Today" : BoardLogic.date(ofDay: day)?.formatted(.dateTime.weekday(.abbreviated)) ?? day
    }

    nonisolated static func dayNumber(_ day: String) -> String {
        BoardLogic.date(ofDay: day)?.formatted(.dateTime.day()) ?? day
    }

    /// The band's title: "Today · Thursday 30 October", or the day's own name.
    nonisolated static func title(day: String, today: String) -> String {
        guard let date = BoardLogic.date(ofDay: day) else { return day }
        // "Thursday 30 October", as the study writes it: no comma.
        let name = [date.formatted(.dateTime.weekday(.wide)), date.formatted(.dateTime.day()), date.formatted(.dateTime.month(.wide))]
            .joined(separator: " ")
        return day == today ? "Today · \(name)" : name
    }

    /// The band's line: "5 planned · 4h 45m of 6h · 3 meetings".
    nonisolated static func summary(planned: Int, capacity: BoardLogic.Capacity, meetings: Int) -> String {
        var parts = ["\(planned) planned"]
        if capacity.planned > 0 || capacity.limit > 0 { parts.append(capacity.line) }
        if meetings > 0 { parts.append(meetings == 1 ? "1 meeting" : "\(meetings) meetings") }
        return parts.joined(separator: " · ")
    }

    /// Under the capacity: "1h 15m free", "45m over", or nothing without a workday.
    nonisolated static func free(_ c: BoardLogic.Capacity) -> String? {
        guard c.limit > 0 else { return nil }
        return c.planned > c.limit ? "\(BoardLogic.duration(minutes: c.planned - c.limit)) over"
                                   : "\(BoardLogic.duration(minutes: c.limit - c.planned)) free"
    }

    // MARK: - Not planned

    /// What is not on a day yet and not done, in the stages' order.
    nonisolated static func unplanned(_ board: Board) -> [BoardTask] {
        let order = Dictionary(uniqueKeysWithValues: BoardStage.allCases.enumerated().map { ($0.element, $0.offset) })
        return board.tasks.filter { $0.day == nil && !$0.isDone }
            .sorted { (order[BoardLogic.stage(of: $0)] ?? 0, $0.order) < (order[BoardLogic.stage(of: $1)] ?? 0, $1.order) }
    }

    struct Section: Identifiable, Equatable {
        let stage: BoardStage
        let tasks: [BoardTask]
        var id: String { stage.rawValue }
        var title: String { stage.name }
    }

    /// Not planned, by stage: Plan first (ready to plan), then Triage
    /// and Intake, then the rest of the way.
    nonisolated static func sections(_ board: Board) -> [Section] {
        let tasks = unplanned(board)
        let order: [BoardStage] = [.plan, .triage, .intake, .build, .verify, .evidence, .ship]
        return order.compactMap { s in
            let rows = tasks.filter { BoardLogic.stage(of: $0) == s }
            return rows.isEmpty ? nil : Section(stage: s, tasks: rows)
        }
    }

    // MARK: - The day

    struct Rows: Equatable {
        /// The block under way, or a card whose agent works.
        var now: [BoardTask] = []
        var later: [BoardTask] = []
        var earlier: [BoardTask] = []
        /// On the day with no time.
        var untimed: [BoardTask] = []
    }

    nonisolated static func end(_ t: BoardTask, snap: Int = 15) -> Int? {
        t.startMinute.map { $0 + BoardLogic.blockMinutes(t.estimateMinutes, snap: snap) }
    }

    /// Minutes past midnight, read from one clock reading.
    nonisolated static func minute(of date: Date, calendar: Calendar = .current) -> Int {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0) * 60 + (c.minute ?? 0)
    }

    /// The wall-clock time `minute` minutes past midnight on `date`'s day:
    /// 10:00 is 10:00 on a day the clocks change, never midnight plus 600
    /// minutes. A minute past the day's end is that time the next day.
    nonisolated static func date(minute: Int, of date: Date, calendar: Calendar = .current) -> Date {
        let start = calendar.startOfDay(for: date)
        let days = minute >= 0 ? minute / (24 * 60) : -((-minute + 24 * 60 - 1) / (24 * 60))
        let m = minute - days * 24 * 60
        let day = calendar.date(byAdding: .day, value: days, to: start) ?? start
        return calendar.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: day)
            ?? calendar.date(byAdding: .minute, value: m, to: day) ?? day
    }

    /// Whether a card has a time on `day`: a card carried over from an
    /// earlier day keeps its old time, which is no time today.
    nonisolated static func isTimed(_ t: BoardTask, on day: String) -> Bool {
        t.startMinute != nil && t.day == day
    }

    /// The day's cards in their places. Only today has a now; another day's
    /// timed cards are all "later". Done cards with no time are earlier.
    nonisolated static func rows(_ tasks: [BoardTask], day: String, isToday: Bool, nowMinute: Int, running: Set<UUID> = [],
                                 snap: Int = 15) -> Rows {
        var r = Rows()
        let timed = tasks.filter { isTimed($0, on: day) }.sorted { ($0.startMinute!, $0.number) < ($1.startMinute!, $1.number) }
        for t in timed {
            let start = t.startMinute!, finish = end(t, snap: snap)!
            if !isToday { r.later.append(t) }
            else if t.isDone || finish <= nowMinute { r.earlier.append(t) }
            else if start <= nowMinute { r.now.append(t) }
            else { r.later.append(t) }
        }
        let untimed = tasks.filter { !isTimed($0, on: day) }
        r.earlier += untimed.filter(\.isDone)
        let loose = untimed.filter { !$0.isDone }
        // An agent at work is now, even with no time on it.
        if isToday, r.now.isEmpty, let working = loose.first(where: { running.contains($0.id) && !$0.isDone }) {
            r.now.append(working)
            r.untimed = loose.filter { $0.id != working.id }
        } else {
            r.untimed = loose
        }
        return r
    }

    /// "10:00 – 11:30", or nil with no time on `day`.
    nonisolated static func timeRange(_ t: BoardTask, on day: String? = nil, snap: Int = 15) -> String? {
        if let day, !isTimed(t, on: day) { return nil }
        guard let s = t.startMinute, let e = end(t, snap: snap) else { return nil }
        return String(format: "%02d:%02d – %02d:%02d", s / 60, s % 60, e / 60 % 24, e % 60)
    }

    /// The days' cards in one pass over the board, each in the order
    /// `BoardLogic.tasks(onDay:)` gives: today also holds what is left open
    /// from earlier days.
    nonisolated static func byDay(_ days: [String], board: Board, today: String) -> [String: [BoardTask]] {
        let wanted = Set(days)
        var out: [String: [BoardTask]] = Dictionary(uniqueKeysWithValues: days.map { ($0, []) })
        for t in board.tasks {
            guard let d = t.day else { continue }
            if wanted.contains(d) { out[d, default: []].append(t) }
            // Left open on an earlier day: on that day, and carried onto today.
            if d < today, !t.isDone, wanted.contains(today) { out[today, default: []].append(t) }
        }
        return out.mapValues { list in
            list.sorted { a, b in
                if a.isDone != b.isDone { return !a.isDone }
                return (a.dayOrder ?? a.order, a.number) < (b.dayOrder ?? b.order, b.number)
            }
        }
    }

    /// Plan my day's blocks the capacity bar adds, lighter: only those of the
    /// day's cards (`tasks`) with no estimate yet. An estimated card is
    /// already one of the bar's pieces.
    nonisolated static func proposed(_ blocks: [DayPlanner.Block], tasks: [BoardTask]) -> [Int] {
        let unestimated = Set(tasks.filter { $0.estimateMinutes == nil && !$0.isDone }.map(\.id))
        return blocks.filter { unestimated.contains($0.taskId) }.map(\.minutes)
    }

    /// The capacity bar's pieces: each card's minutes, in the day's order.
    nonisolated static func segments(_ tasks: [BoardTask], board: Board) -> [Int] {
        tasks.filter { !$0.isDone }.compactMap { t in
            let excluded = t.labels.contains { n in board.labels.contains { $0.name.caseInsensitiveCompare(n) == .orderedSame && $0.excludedFromCapacity } }
            return excluded ? nil : t.estimateMinutes
        }
    }
}
