import Foundation
import FoundationModels

/// "Plan my day": today's untimed tasks laid into the day's free time around
/// the calendar and what is already timeboxed, most pressing first. Pure:
/// it proposes, the rail shows it dashed, and nothing changes until Keep
/// (ask, show, then do).
enum DayPlanner {
    struct Block: Equatable, Sendable, Identifiable {
        var id: UUID { taskId }
        let taskId: UUID
        let title: String
        let start: Int
        let minutes: Int
    }

    struct Proposal: Equatable, Sendable {
        var blocks: [Block]
        /// Today's tasks that did not fit before the day's end.
        var leftOver: [UUID]
        /// Focus blocks, enough to meet the daily goal (`FocusBlocks.suggest`); dashed until kept.
        var focus: [FocusBlocks.Suggestion] = []
        var minutes: Int { blocks.reduce(0) { $0 + $1.minutes } }
        var focusMinutes: Int { focus.reduce(0) { $0 + $1.minutes } }
    }

    /// Free minutes of the day from `from` to `end`, outside `busy` spans.
    nonisolated static func gaps(from: Int, to end: Int, busy: [(Int, Int)]) -> [(Int, Int)] {
        var out: [(Int, Int)] = []
        var cursor = from
        for (s, e) in busy.sorted(by: { $0.0 < $1.0 }) where e > cursor {
            if s > cursor { out.append((cursor, min(s, end))) }
            cursor = max(cursor, e)
            if cursor >= end { break }
        }
        if cursor < end { out.append((cursor, end)) }
        return out.filter { $0.1 > $0.0 }
    }

    nonisolated static func plan(board: Board, today: String, events: [CalendarEventItem], now: Date, calendar: Calendar = .current,
                                 breakMinutes: Int = 5) -> Proposal {
        let snap = max(5, board.settings.snapMinutes)
        let c = calendar.dateComponents([.hour, .minute], from: now)
        let nowMinute = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        let begin = max(board.settings.dayStartsAt, Int((Double(nowMinute) / Double(snap)).rounded(.up)) * snap)
        let end = board.settings.dayEndsAt
        func minute(_ d: Date) -> Int { let c = calendar.dateComponents([.hour, .minute], from: d); return (c.hour ?? 0) * 60 + (c.minute ?? 0) }
        var busy: [(Int, Int)] = events.filter { !$0.isAllDay && calendar.isDate($0.startDate, inSameDayAs: now) }
            .map { (minute($0.startDate), max(minute($0.endDate), minute($0.startDate) + 15)) }
        let todays = BoardLogic.tasks(onDay: today, of: board, today: today).filter { !$0.isDone }
        // A card carried from an earlier day has no time today: not busy, and placed like any other.
        let timed = todays.filter { TodayPlan.isTimed($0, on: today) }
        busy += timed.compactMap { t in t.startMinute.map { ($0, $0 + BoardLogic.blockMinutes(t.estimateMinutes, snap: board.settings.snapMinutes)) } }
        // Most pressing first: due soonest, then priority, then the column's order.
        let open = todays.filter { !TodayPlan.isTimed($0, on: today) && $0.runs.isEmpty }.sorted { a, b in
            let da = a.dueAt ?? .distantFuture, db = b.dueAt ?? .distantFuture
            if da != db { return da < db }
            if a.effectivePriority.bars != b.effectivePriority.bars { return a.effectivePriority.bars > b.effectivePriority.bars }
            return (a.order, a.number) < (b.order, b.number)
        }
        var free = gaps(from: begin, to: end, busy: busy)
        var blocks: [Block] = [], left: [UUID] = []
        for t in open {
            // The timeline's length for it (`BoardLogic.blockMinutes`), on the grid.
            let length = Int((Double(BoardLogic.blockMinutes(t.estimateMinutes, snap: board.settings.snapMinutes)) / Double(snap)).rounded(.up)) * snap
            guard let i = free.firstIndex(where: { $0.1 - $0.0 >= length }) else { left.append(t.id); continue }
            let start = free[i].0
            blocks.append(Block(taskId: t.id, title: t.title, start: start, minutes: length))
            let next = start + length + breakMinutes
            if next < free[i].1 { free[i].0 = Int((Double(next) / Double(snap)).rounded(.up)) * snap } else { free.remove(at: i) }
            free = free.filter { $0.1 > $0.0 }
        }
        return Proposal(blocks: blocks, leftOver: left)
    }
}

/// Estimates and labels for tasks that have none, from Apple's on-device
/// model: only the tasks' titles go in, nothing leaves the Mac, nothing is
/// kept until the user says so. Never in the test host.
@MainActor
enum PlanSuggestions {
    @Generable
    struct Guess {
        @Guide(description: "The task's number in the list, from 1")
        var number: Int
        @Guide(description: "Minutes the task most likely takes, between 5 and 240, in steps of 5")
        var minutes: Int
        @Guide(description: "One of the given labels that fits the task, or empty when none does")
        var label: String
    }

    @Generable
    struct Guesses {
        var items: [Guess]
    }

    struct Suggestion: Equatable, Sendable {
        let taskId: UUID
        let minutes: Int
        let label: String?
    }

    enum Failure: LocalizedError {
        case unavailable, tests
        var errorDescription: String? {
            switch self {
            case .unavailable: "Suggestions need Apple Intelligence on this Mac."
            case .tests: "No model in the test host."
            }
        }
    }

    /// One task as the model reads it: its number and title, then the start
    /// of its description and its acceptance criteria, when it has them.
    nonisolated static func describe(_ task: BoardTask, number: Int, descriptionLimit: Int = 400) -> String {
        var lines = ["\(number). \(task.title)"]
        let d = task.brief.trimmingCharacters(in: .whitespacesAndNewlines)
        if !d.isEmpty { lines.append("   Description: " + (d.count > descriptionLimit ? String(d.prefix(descriptionLimit)) + "…" : d).replacingOccurrences(of: "\n", with: " ")) }
        if !task.acceptance.isEmpty { lines.append("   Acceptance: " + task.acceptance.map(\.text).joined(separator: "; ")) }
        if !task.checklist.isEmpty { lines.append("   Subtasks: \(task.checklist.count)") }
        return lines.joined(separator: "\n")
    }

    static func estimate(_ tasks: [BoardTask], labels: [String]) async throws -> [Suggestion] {
        guard !HookServer.isTestHost else { throw Failure.tests }
        guard SystemLanguageModel.default.availability == .available else { throw Failure.unavailable }
        let list = tasks.prefix(20).enumerated().map { describe($0.element, number: $0.offset + 1) }.joined(separator: "\n\n")
        let session = LanguageModelSession(model: .default, instructions: """
            You estimate how long a person's to-do items take, and pick a label for each from a fixed list. \
            Read each task's description and acceptance criteria: they say how much work it is. \
            Be realistic and brief. Labels: \(labels.isEmpty ? "none" : labels.joined(separator: ", ")).
            """)
        let reply = try await session.respond(to: "Estimate these tasks:\n\(list)", generating: Guesses.self)
        return reply.content.items.compactMap { g in
            guard tasks.indices.contains(g.number - 1) else { return nil }
            let label = labels.first { $0.caseInsensitiveCompare(g.label) == .orderedSame }
            return Suggestion(taskId: tasks[g.number - 1].id, minutes: min(240, max(5, (g.minutes / 5) * 5)), label: label)
        }
    }
}
