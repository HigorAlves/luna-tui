import Foundation

/// Previous sessions (Labs: Session tools), pure: what Close keeps, for how
/// long, and the words Previous and Clear history say. Close moves a session
/// Luna runs here with its model, mode and folder (`SavedSession.closedAt`);
/// Restore brings it back where it was. Terminal sessions are never here:
/// they are the terminal's.
enum PreviousSessions {
    /// The closed sessions past what Settings → Sessions keeps (`keepDays`,
    /// nil: forever), purged at launch.
    nonisolated static func expired(_ closed: [(id: UUID, closedAt: Date)], keepDays: Int?, now: Date) -> [UUID] {
        guard let keepDays else { return [] }
        let limit = now.addingTimeInterval(-Double(keepDays) * 86_400)
        return closed.filter { $0.closedAt < limit }.map(\.id)
    }

    /// Newest closed first.
    nonisolated static func ordered(_ saved: [SavedSession]) -> [SavedSession] {
        saved.sorted { ($0.closedAt ?? .distantPast) > ($1.closedAt ?? .distantPast) }
    }

    /// "closed today", "closed yesterday", "closed 12 Nov".
    nonisolated static func closedLine(_ closedAt: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(closedAt, inSameDayAs: now) { return "closed today" }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(closedAt, inSameDayAs: y) { return "closed yesterday" }
        let f = DateFormatter()
        f.calendar = calendar; f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = calendar.isDate(closedAt, equalTo: now, toGranularity: .year) ? "d MMM" : "d MMM yyyy"
        return "closed " + f.string(from: closedAt)
    }

    /// "23 · kept 30 days".
    nonisolated static func keptLine(count: Int, keepDays: Int?) -> String {
        "\(count) · " + (keepDays.map { "kept \($0) days" } ?? "kept until you delete it")
    }

    /// Settings' menu: "7 days" … "Forever".
    nonisolated static func keepLabel(_ days: Int?) -> String { days.map { "\($0) days" } ?? "Forever" }

    /// What Clear history asks: with Previous it moves the idle sessions there.
    nonisolated static func clearWords(count: Int, keeps: Bool) -> (title: String, button: String, message: String) {
        let n = "\(count) session\(count == 1 ? "" : "s")"
        return keeps
            ? ("Move \(n) to Previous sessions?", "Move to Previous",
               "Sessions working or waiting on you stay. Previous sessions keeps them for as long as you chose, with Restore.")
            : ("Remove \(n) from Luna's window?", "Remove", "Sessions working or waiting on you stay. This cannot be undone.")
    }
}
