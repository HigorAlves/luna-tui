import Foundation
import LunaDesign

/// Focus on the day, pure (docs/design/island/island-redesign.html, "Focus" ·
/// focus on the day): Plan my day's focus blocks in the gaps between
/// meetings, enough to meet the daily goal, and what the day's timelines
/// draw in focus red — the window's (`TimeboxRail`) and the notch's strip
/// (`NotchMiniTimeline`'s `.focus` and `.suggestion`).
enum FocusBlocks {
    /// A focus block Plan my day suggests: shown dashed, kept only on Keep.
    struct Suggestion: Equatable, Sendable, Identifiable {
        var id: String { "focus-\(start)" }
        let start: Int
        let minutes: Int
        let taskId: UUID?
        var end: Int { start + minutes }
    }

    /// A focus session's span on the clock, from the history.
    struct Span: Equatable, Sendable {
        let start: Date
        let end: Date
    }

    /// Blocks for `needed` minutes of focus, each the focus length on the
    /// board's grid, earliest first in the free time from `now` (or the day's
    /// start) to the day's end, around `busy` spans, a break after each.
    nonisolated static func plan(needed: Int, focusMinutes: Int, busy: [(Int, Int)], from begin: Int, to end: Int,
                                 snap: Int, breakMinutes: Int = 5, taskId: UUID?) -> [Suggestion] {
        let grid = max(5, snap)
        let length = Int((Double(max(5, focusMinutes)) / Double(grid)).rounded(.up)) * grid
        var left = needed
        var free = DayPlanner.gaps(from: begin, to: end, busy: busy)
        var out: [Suggestion] = []
        while left > 0, let i = free.firstIndex(where: { $0.1 - $0.0 >= length }) {
            let start = free[i].0
            out.append(Suggestion(start: start, minutes: length, taskId: taskId))
            left -= length
            let next = Int((Double(start + length + breakMinutes) / Double(grid)).rounded(.up)) * grid
            if next < free[i].1 { free[i].0 = next } else { free.remove(at: i) }
            free = free.filter { $0.1 > $0.0 }
        }
        return out
    }

    /// Plan my day's focus for `today`: what the goal still needs after the
    /// focus done and the blocks kept, around the calendar's meetings, the
    /// timed cards and the task blocks it proposes. On the most pressing
    /// approved ticket (`FocusPick`), or none.
    nonisolated static func suggest(board: Board, today: String, events: [CalendarEventItem], taskBlocks: [DayPlanner.Block],
                                    goalMinutes: Int, focusedMinutes: Double, focusMinutes: Int, now: Date,
                                    calendar: Calendar = .current) -> [Suggestion] {
        let kept = board.focusBlocks.filter { $0.day == today }
        let needed = goalMinutes - Int(focusedMinutes.rounded()) - kept.reduce(0) { $0 + $1.minutes }
        guard goalMinutes > 0, needed > 0 else { return [] }
        let snap = max(5, board.settings.snapMinutes)
        func minute(_ d: Date) -> Int { let c = calendar.dateComponents([.hour, .minute], from: d); return (c.hour ?? 0) * 60 + (c.minute ?? 0) }
        let nowMinute = minute(now)
        let begin = max(board.settings.dayStartsAt, Int((Double(nowMinute) / Double(snap)).rounded(.up)) * snap)
        var busy: [(Int, Int)] = events.filter { !$0.isAllDay && calendar.isDate($0.startDate, inSameDayAs: now) }
            .map { (minute($0.startDate), max(minute($0.endDate), minute($0.startDate) + 15)) }
        busy += board.tasks.filter { TodayPlan.isTimed($0, on: today) && !$0.isDone }.compactMap { t in
            t.startMinute.map { ($0, $0 + BoardLogic.blockMinutes(t.estimateMinutes, snap: board.settings.snapMinutes)) }
        }
        busy += taskBlocks.map { ($0.start, $0.start + $0.minutes) }
        busy += kept.map { ($0.startMinute, $0.endMinute) }
        return plan(needed: needed, focusMinutes: focusMinutes, busy: busy, from: begin, to: board.settings.dayEndsAt,
                    snap: snap, taskId: FocusPick.tickets(board: board, today: today).first?.id)
    }

    /// The kept blocks of `day`, as the board keeps them.
    nonisolated static func kept(_ day: String, board: Board) -> [BoardFocusBlock] {
        board.focusBlocks.filter { $0.day == day }.sorted { $0.startMinute < $1.startMinute }
    }

    /// Keeps the suggestions on `day`: a block over one already kept is left
    /// out. Returns the blocks kept, for Plan my day's Undo.
    @discardableResult
    nonisolated static func keep(_ suggestions: [Suggestion], on day: String, in board: inout Board) -> [UUID] {
        var kept: [UUID] = []
        for s in suggestions where !board.focusBlocks.contains(where: { $0.day == day && $0.startMinute < s.end && s.start < $0.endMinute }) {
            let block = BoardFocusBlock(day: day, startMinute: s.start, minutes: s.minutes, taskId: s.taskId)
            board.focusBlocks.append(block)
            kept.append(block.id)
        }
        // Kept blocks of days long past go: the timeline never shows them again.
        if let cutoff = FocusStore.date(from: day).map({ FocusStore.dayString(from: $0.addingTimeInterval(-14 * 86_400)) }) {
            board.focusBlocks.removeAll { $0.day < cutoff }
        }
        return kept
    }

    /// What a timeline draws in focus red, for the day: focus done or running
    /// (filled and hatched), blocks kept (filled and hatched), suggestions (dashed).
    struct Item: Equatable, Sendable, Identifiable {
        enum Kind: Equatable, Sendable { case done, kept, suggested }
        let id: String
        let kind: Kind
        let start: Int
        let end: Int
        var taskId: UUID? = nil
    }

    nonisolated static func items(day: String, board: Board, spans: [Span], running: Span? = nil, suggestions: [Suggestion] = [],
                                  calendar: Calendar = .current) -> [Item] {
        items(day: day, board: board, spans: spans, running: [running].compactMap { $0 }, suggestions: suggestions, calendar: calendar)
    }

    /// `running`: the focus under way, a pause a gap (`PomodoroEngine.focusSpans(now:)`).
    nonisolated static func items(day: String, board: Board, spans: [Span], running: [Span], suggestions: [Suggestion] = [],
                                  calendar: Calendar = .current) -> [Item] {
        func minute(_ d: Date) -> Int { let c = calendar.dateComponents([.hour, .minute], from: d); return (c.hour ?? 0) * 60 + (c.minute ?? 0) }
        var out: [Item] = []
        // Each span's part on `day`: one past midnight is split there.
        let dayStart = BoardLogic.date(ofDay: day, calendar: calendar)
        let dayEnd = dayStart.flatMap { calendar.date(byAdding: .day, value: 1, to: $0) }
        for (i, s) in (spans + running).enumerated() {
            guard let dayStart, let dayEnd, s.start < dayEnd, s.end > dayStart || s.start >= dayStart else { continue }
            let a = s.start < dayStart ? 0 : minute(s.start)
            let b = s.end >= dayEnd ? 24 * 60 : max(minute(s.end), a + 1)
            out.append(Item(id: "done-\(i)-\(a)", kind: .done, start: a, end: b))
        }
        for k in kept(day, board: board) {
            out.append(Item(id: "kept-\(k.id)", kind: .kept, start: k.startMinute, end: k.endMinute, taskId: k.taskId))
        }
        for s in suggestions {
            out.append(Item(id: "suggested-\(s.start)", kind: .suggested, start: s.start, end: s.end, taskId: s.taskId))
        }
        return out.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
    }

    /// The notch's Today strip: its blocks, `.focus` for done, running and
    /// kept, `.suggestion` for a suggested one (`NotchMiniTimeline`).
    /// Minutes are the wall clock's (`TodayPlan.date`), as the rest of Today reads them.
    nonisolated static func strip(_ items: [Item], on dayStart: Date, calendar: Calendar = .current) -> [NotchMiniTimeline.Block] {
        items.map { i in
            NotchMiniTimeline.Block(id: i.id, kind: i.kind == .suggested ? .suggestion : .focus,
                                    start: TodayPlan.date(minute: i.start, of: dayStart, calendar: calendar),
                                    end: TodayPlan.date(minute: i.end, of: dayStart, calendar: calendar))
        }
    }

    /// The Today header's words: "Focus 1 h 15 m of 2 h goal".
    nonisolated static func goalLine(focusedMinutes: Double, goalMinutes: Int) -> String {
        let done = FocusWords.length(seconds: focusedMinutes * 60)
        guard goalMinutes > 0 else { return "Focus \(done)" }
        return "Focus \(done) of \(FocusWords.length(seconds: TimeInterval(goalMinutes) * 60)) goal"
    }
}
