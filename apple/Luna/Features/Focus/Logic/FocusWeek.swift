import Foundation

/// The Focus tab's week, pure: Monday to Sunday of this week, each day's
/// focused minutes split by project, against the daily goal
/// (docs/design/island/island-redesign.html, "Focus" · before: THIS WEEK).
///
/// The day's total is the history's (`FocusStore`, every device); a
/// project's share is what its tickets' focus logs say for that day
/// (`BoardTask.focusLog`). What no ticket claims is focus on nothing in
/// particular, drawn in the island's quiet white.
enum FocusWeek {
    struct Segment: Equatable, Sendable {
        /// The project; nil is focus on no project's ticket.
        let projectId: UUID?
        let minutes: Double
    }

    struct Day: Equatable, Sendable, Identifiable {
        var id: String { date }
        let date: String
        /// "M", "T", … "S".
        let initial: String
        let isToday: Bool
        /// After today: nothing to draw yet.
        let isFuture: Bool
        /// Biggest share first, so the bars stack the same way every day.
        let segments: [Segment]
        var minutes: Double { segments.reduce(0) { $0 + $1.minutes } }
    }

    struct Legend: Equatable, Sendable {
        let projectId: UUID
        let name: String
        let hex: String
    }

    /// This week's seven days, Monday first.
    nonisolated static func days(store: FocusStore, board: Board, today: String, calendar: Calendar = .current) -> [Day] {
        guard let date = FocusStore.date(from: today) else { return [] }
        let weekday = calendar.component(.weekday, from: date)   // 1 = Sunday
        let back = (weekday + 5) % 7                              // days since Monday
        let monday = FocusStore.day(today, offsetBy: -back)
        let totals = Dictionary(store.days.map { ($0.date, $0.minutes) }, uniquingKeysWith: +)
        let initials = ["M", "T", "W", "T", "F", "S", "S"]
        return (0..<7).map { i in
            let key = FocusStore.day(monday, offsetBy: i)
            var byProject: [UUID: Double] = [:]
            for t in board.tasks {
                guard let s = t.focusLog[key], s > 0, let p = t.projectId else { continue }
                byProject[p, default: 0] += Double(s) / 60
            }
            let claimed = byProject.values.reduce(0, +)
            // The history is the day's truth: a log from a task since deleted never makes a day longer.
            let total = max(totals[key] ?? 0, claimed)
            var segments = byProject.map { Segment(projectId: $0.key, minutes: $0.value) }
                .sorted { ($0.minutes, $0.projectId?.uuidString ?? "") > ($1.minutes, $1.projectId?.uuidString ?? "") }
            if total - claimed >= 0.5 { segments.append(Segment(projectId: nil, minutes: total - claimed)) }
            return Day(date: key, initial: initials[i], isToday: key == today, isFuture: key > today, segments: segments)
        }
    }

    /// The projects the week's bars show, most focused first, with their colours.
    nonisolated static func legend(_ days: [Day], board: Board, limit: Int = 3) -> [Legend] {
        var minutes: [UUID: Double] = [:]
        for d in days { for s in d.segments { if let p = s.projectId { minutes[p, default: 0] += s.minutes } } }
        return minutes.sorted { $0.value > $1.value }.prefix(limit).compactMap { id, _ in
            board.project(id).map { Legend(projectId: id, name: $0.name, hex: hex(of: $0)) }
        }
    }

    /// A project's colour, as the board draws it.
    nonisolated static func hex(of project: BoardProject) -> String {
        BoardPalette.hex(project.hue)
    }

    /// The chart's top: the goal or the longest day, whichever is more, so the goal's line always shows.
    nonisolated static func scale(_ days: [Day], goalMinutes: Int) -> Double {
        max(Double(goalMinutes), days.map(\.minutes).max() ?? 0, 1)
    }

    /// "goal 2 h", "goal 90 m"; nil with no goal.
    nonisolated static func goalWords(_ minutes: Int) -> String? {
        guard minutes > 0 else { return nil }
        return "goal " + FocusWords.length(seconds: TimeInterval(minutes) * 60)
    }
}
