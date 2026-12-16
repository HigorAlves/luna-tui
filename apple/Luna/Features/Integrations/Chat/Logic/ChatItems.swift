import Foundation

/// What the chat tools' inboxes (Slack's, `SlackItems`; Teams',
/// `TeamsItems`) decide alike, pure: how long an item stays, the always-P0
/// words, the rules' floor and your override on a triage, a text's first
/// line, the snooze times, the board project a channel's name points to.
enum ChatItems {
    /// An FYI nobody touched for this long is done; so is a thread waiting
    /// on others that went this long without a word since yours.
    static let fyiDoneAfter: TimeInterval = 7 * 86_400
    /// Done items stay this long, then go.
    static let keepDone: TimeInterval = 30 * 86_400

    /// The always-P0 word a text trips, as the text has it: "crashes" for "crash".
    static func p0Word(in text: String, words: [String]) -> String? {
        for word in words where !word.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let r = text.range(of: word.trimmingCharacters(in: .whitespaces), options: .caseInsensitive) else { continue }
            var lo = r.lowerBound, hi = r.upperBound
            while lo > text.startIndex, text[text.index(before: lo)].isLetter || text[text.index(before: lo)].isNumber { lo = text.index(before: lo) }
            while hi < text.endIndex, text[hi].isLetter || text[hi].isNumber { hi = text.index(after: hi) }
            return String(text[lo..<hi])
        }
        return nil
    }

    /// A model's triage raised to the rules' floor; a hand override is left alone.
    static func withFloor(_ t: ChatTriage, _ floor: ChatPriority?) -> ChatTriage {
        guard let floor, !t.overridden, let p = ChatPriority.higher(t.priority, floor), p != t.priority else { return t }
        var raised = t
        raised.priority = p
        return raised
    }

    /// A priority you set outlives a new triage.
    static func keepOverride(_ previous: ChatTriage?, _ next: ChatTriage) -> ChatTriage {
        guard let previous, previous.overridden else { return next }
        var kept = next
        kept.priority = previous.priority
        kept.overridden = true
        kept.by = .you
        return kept
    }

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

    /// The project whose name shares the most words with the channel's: #luna-feedback → luna-notch.
    static func project(for channel: String, in projects: [BoardProject]) -> UUID? {
        func words(_ s: String) -> Set<String> {
            Set(s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 3 })
        }
        let c = words(channel)
        let scored = projects.filter { !$0.archived }.map { ($0, words($0.name).intersection(c).count) }.filter { $0.1 > 0 }
        return scored.max { $0.1 < $1.1 }?.0.id
    }
}

/// What both chat tools' surfaces say, pure.
enum ChatWords {
    /// "12 m", "2 h", "3 d": the largest unit that fits, one at least.
    static func span(_ seconds: TimeInterval) -> String {
        let s = abs(seconds)
        if s >= 86_400 { return "\(Int(s / 86_400)) d" }
        if s >= 3_600 { return "\(Int(s / 3_600)) h" }
        return "\(max(1, Int((s / 60).rounded(.up)))) m"
    }

    /// The settled group's heading: "Settled by your rules · 6".
    static func settled(_ count: Int) -> String { "Settled by your rules · \(count)" }

    /// "10 m", "1 h", "1 d", "off".
    static func minutes(_ m: Int?) -> String {
        guard let m else { return "off" }
        if m % 1_440 == 0 { return "\(m / 1_440) d" }
        if m % 60 == 0 { return "\(m / 60) h" }
        return "\(m) m"
    }
}
