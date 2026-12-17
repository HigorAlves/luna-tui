import Foundation

/// The coach's arithmetic: what came back most this week, and how much was written and said.
enum PatternTally {
    /// Fixes of one rule taken on one day.
    struct Taken: Equatable, Sendable {
        var rule: String
        /// `yyyy-MM-dd`.
        var day: String
        var count: Int
    }

    struct Activity: Equatable, Sendable {
        var day: String
        var fixes: Int
        var rewrites: Int
        var seconds: Double
    }

    struct RuleCount: Equatable, Sendable {
        var rule: String
        var count: Int
    }

    struct WeekSummary: Equatable, Sendable {
        var top: [RuleCount]
        var fixesTaken: Int
        var rewrites: Int
        var secondsTalked: Double
    }

    static let shown = 3

    /// The seven days ending today.
    static func week(taken: [Taken], activity: [Activity], muted: [String], now: Date,
                     calendar: Calendar = .current) -> WeekSummary {
        let days = Set((0..<7).compactMap { calendar.date(byAdding: .day, value: -$0, to: now) }.map { dayString($0, calendar) })
        let inWeek = taken.filter { days.contains($0.day) }
        var counts: [String: Int] = [:]
        var latest: [String: String] = [:]
        for t in inWeek {
            counts[t.rule, default: 0] += t.count
            latest[t.rule] = max(latest[t.rule] ?? "", t.day)
        }
        let mutedSet = Set(muted)
        let top = counts.filter { !mutedSet.contains($0.key) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : (latest[$0.key] ?? "") > (latest[$1.key] ?? "") }
            .prefix(shown)
            .map { RuleCount(rule: $0.key, count: $0.value) }
        let recent = activity.filter { days.contains($0.day) }
        return WeekSummary(top: top, fixesTaken: inWeek.reduce(0) { $0 + $1.count },
                           rewrites: recent.reduce(0) { $0 + $1.rewrites },
                           secondsTalked: recent.reduce(0) { $0 + $1.seconds })
    }

    static func dayString(_ date: Date, _ calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

/// Home offers the recap once a calendar week, and only when there is something to say.
enum RecapSchedule {
    static let minimumFixes = 3

    static func isDue(now: Date, lastShown: Date?, fixesThisWeek: Int, calendar: Calendar = .current) -> Bool {
        guard fixesThisWeek >= minimumFixes else { return false }
        guard let lastShown else { return true }
        var mondays = calendar
        mondays.firstWeekday = 2
        return !mondays.isDate(lastShown, equalTo: now, toGranularity: .weekOfYear)
    }
}

/// A drill's answer, checked the way a reader would: case, accents and
/// punctuation don't matter, the words do.
enum DrillCheck {
    static func matches(answer: String, typed: String) -> Bool {
        let a = normalized(answer)
        return !a.isEmpty && a == normalized(typed)
    }

    static func normalized(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let kept = folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "'" || $0 == " " }
        return String(String.UnicodeScalarView(kept)).split(separator: " ").joined(separator: " ")
    }
}
