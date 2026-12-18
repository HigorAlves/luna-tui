import Foundation

/// What the Inbox shows of an item's text and snooze, pure: a text's first
/// line and the snooze times.
enum ChatItems {
    /// The first non-blank line, cut to fit a row.
    static func firstLine(_ text: String, max: Int = 90) -> String {
        let line = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        return line.count > max ? String(line.prefix(max - 1)) + "…" : line
    }

    struct SnoozeOption: Equatable, Sendable {
        var label: String
        var until: Date
    }

    /// 1 hour, 3 hours, tomorrow 9:00, next Monday 9:00 (a Monday's is the
    /// following one), in the calendar's time zone.
    static func snoozeOptions(now: Date, calendar: Calendar = .current) -> [SnoozeOption] {
        let today = calendar.startOfDay(for: now)
        let nine = { (d: Date) in calendar.date(bySettingHour: 9, minute: 0, second: 0, of: d) ?? d }
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today
        let weekday = calendar.component(.weekday, from: now)   // Sunday 1 … Monday 2
        var days = (2 - weekday + 7) % 7
        if days == 0 { days = 7 }
        let monday = calendar.date(byAdding: .day, value: days, to: today) ?? today
        return [SnoozeOption(label: "1 hour", until: now.addingTimeInterval(3_600)),
                SnoozeOption(label: "3 hours", until: now.addingTimeInterval(3 * 3_600)),
                SnoozeOption(label: "Tomorrow 9:00", until: nine(tomorrow)),
                SnoozeOption(label: "Next Monday 9:00", until: nine(monday))]
    }
}
