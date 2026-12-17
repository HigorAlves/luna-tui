import Foundation

/// One message your click armed to send by itself later (Labs: Session
/// tools, GxAutomation pins 42 and 43), pure: Continue where you stopped
/// after a limit, Send at a time, Send when another session finishes. A one-shot timer
/// (or the other session's turn end), kept with its session; any message of yours or
/// Cancel takes it away; missed by `missLimit` or more (the Mac asleep) it is
/// skipped and said, never sent late. Luna sends nothing else by itself.
struct ArmedSend: Codable, Equatable, Sendable {
    var id = UUID()
    var text: String
    /// When it goes; nil for one that waits on a session.
    var at: Date?
    /// Send when this session's turn ends, and its name for the line.
    var after: UUID? = nil
    var afterTitle: String? = nil

    nonisolated static let continueText = "Continue where you stopped"
    /// A send missed by this much is skipped, not sent late.
    nonisolated static let missLimit: TimeInterval = 3600

    /// Continue at the limit's reset, a minute after it so the limit has lifted.
    nonisolated static func continueAfterLimit(until reset: Date, now: Date = Date()) -> ArmedSend {
        ArmedSend(text: continueText, at: max(reset, now).addingTimeInterval(60))
    }

    enum Decision: Equatable, Sendable {
        case wait(TimeInterval)
        case fire
        case skip
    }

    /// A timed send's moment; one waiting on a session waits for its turn end instead.
    nonisolated static func decide(_ a: ArmedSend, now: Date) -> Decision {
        guard let at = a.at else { return .wait(.greatestFiniteMagnitude) }
        let late = now.timeIntervalSince(at)
        if late < 0 { return .wait(-late) }
        return late < missLimit ? .fire : .skip
    }

    nonisolated static func clock(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    /// "Armed: sends “Continue where you stopped” at 14:00".
    nonisolated static func line(_ a: ArmedSend) -> String {
        if let at = a.at { return "Armed: sends “\(a.text)” at \(clock(at))" }
        return "Armed: sends “\(a.text)” when “\(a.afterTitle ?? "the other session")” finishes"
    }

    /// The thread's marker for one skipped.
    nonisolated static func skipped(_ a: ArmedSend) -> String {
        "Armed send skipped: “\(a.text)” was due at \(a.at.map(clock) ?? "a turn's end") while the Mac was asleep"
    }

    /// The thread's marker for one sent.
    nonisolated static func sent(_ a: ArmedSend) -> String {
        a.at.map { "Sent by your armed send at \(clock($0))" } ?? "Sent by your armed send: “\(a.afterTitle ?? "the other session")” finished"
    }

    /// The thread's marker for one whose session closed before it finished.
    nonisolated static func dropped(_ a: ArmedSend) -> String {
        "Armed send dropped: “\(a.afterTitle ?? "the other session")” closed before it finished"
    }

    // MARK: - The send button's menu (pin 43)

    struct Row: Equatable, Sendable {
        let id: String
        let title: String
        var detail: String? = nil
    }

    /// Send at a few times, then Send when each session at work finishes.
    nonisolated static func laterRows(now: Date, finishing: [(UUID, String)], calendar: Calendar = .current) -> [Row] {
        var rows = [Row(id: "in:1800", title: "In 30 minutes", detail: clock(now.addingTimeInterval(1800))),
                    Row(id: "in:3600", title: "In 1 hour", detail: clock(now.addingTimeInterval(3600)))]
        if let tomorrow = tomorrowMorning(now, calendar: calendar) {
            rows.append(Row(id: "at:\(Int(tomorrow.timeIntervalSince1970))", title: "Tomorrow at \(clock(tomorrow))"))
        }
        rows += finishing.prefix(4).map { Row(id: "after:\($0.0.uuidString)", title: "Send when “\($0.1)” finishes") }
        return rows
    }

    /// Tomorrow at 09:00.
    nonisolated static func tomorrowMorning(_ now: Date, calendar: Calendar = .current) -> Date? {
        calendar.date(byAdding: .day, value: 1, to: now).flatMap { calendar.date(bySettingHour: 9, minute: 0, second: 0, of: $0) }
    }

    /// The menu's pick as a send of `text`; nil for anything else.
    nonisolated static func later(_ id: String, text: String, now: Date, finishing: [(UUID, String)] = []) -> ArmedSend? {
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0] {
        case "in": return TimeInterval(parts[1]).map { ArmedSend(text: text, at: now.addingTimeInterval($0)) }
        case "at": return TimeInterval(parts[1]).map { ArmedSend(text: text, at: Date(timeIntervalSince1970: $0)) }
        case "after":
            guard let id = UUID(uuidString: parts[1]) else { return nil }
            return ArmedSend(text: text, at: nil, after: id, afterTitle: finishing.first { $0.0 == id }?.1)
        default: return nil
        }
    }
}

/// A run you scheduled (Labs: Session tools, GxAutomation pin 43; Settings →
/// Sessions → Schedules), pure: its prompt, folder, engine, days and time,
/// a new or the same session; when it next fires and whether a firing is due.
/// Luna starts it by itself only because you scheduled it.
struct SessionSchedule: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var prompt: String
    /// The folder it runs in, by path.
    var folder: String
    /// The engine (`AgentKind`'s raw value): Claude Code or Codex.
    var engine: String
    /// Calendar weekdays, 1 Sunday … 7 Saturday.
    var weekdays: [Int]
    var hour: Int
    var minute: Int
    /// The same session each time (resumed), else a new one.
    var sameSession = false
    var sessionId: UUID? = nil
    var on = true
    var lastFired: Date? = nil
    var lastSkipped: Date? = nil
    var created = Date()

    nonisolated static let weekdaysOnly = [2, 3, 4, 5, 6]
    /// The engines a schedule may run on.
    nonisolated static let engines: [AgentKind] = [.claudeCode, .codex]

    /// Its next firing after `date`; nil when off or no day is chosen.
    nonisolated static func next(_ s: SessionSchedule, after date: Date, calendar: Calendar = .current) -> Date? {
        guard s.on, !s.weekdays.isEmpty else { return nil }
        for offset in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: date),
                  s.weekdays.contains(calendar.component(.weekday, from: day)),
                  let at = calendar.date(bySettingHour: s.hour, minute: s.minute, second: 0, of: day), at > date else { continue }
            return at
        }
        return nil
    }

    /// The firing due by `now` that has not fired or been skipped yet.
    nonisolated static func due(_ s: SessionSchedule, now: Date, calendar: Calendar = .current) -> Date? {
        let since = [s.lastFired, s.lastSkipped, s.created].compactMap { $0 }.max() ?? s.created
        guard let at = next(s, after: since, calendar: calendar), at <= now else { return nil }
        return at
    }

    /// "09:00".
    nonisolated static func time(_ s: SessionSchedule) -> String {
        let at = Calendar.current.date(bySettingHour: s.hour, minute: s.minute, second: 0, of: Date()) ?? Date()
        return ArmedSend.clock(at)
    }

    /// "Weekdays", "Every day", "Mon, Wed".
    nonisolated static func days(_ s: SessionSchedule) -> String {
        let set = Set(s.weekdays)
        if set == Set(weekdaysOnly) { return "Weekdays" }
        if set.count == 7 { return "Every day" }
        let names = Calendar(identifier: .gregorian).shortWeekdaySymbols
        return s.weekdays.sorted().compactMap { names.indices.contains($0 - 1) ? names[$0 - 1] : nil }.joined(separator: ", ")
    }

    /// "Weekdays at 09:00 · luna-notch · Claude Code · a new session".
    nonisolated static func summary(_ s: SessionSchedule) -> String {
        let engine = AgentKind(rawValue: s.engine)?.displayName ?? s.engine
        return "\(days(s)) at \(time(s)) · \((s.folder as NSString).lastPathComponent) · \(engine) · "
            + (s.sameSession ? "the same session" : "a new session")
    }

    /// What it says of a firing it skipped, while that is its last word.
    nonisolated static func skippedLine(_ s: SessionSchedule) -> String? {
        guard let skipped = s.lastSkipped, skipped > (s.lastFired ?? .distantPast) else { return nil }
        return "The run at \(ArmedSend.clock(skipped)) was skipped: the Mac was asleep."
    }
}
