import Foundation

/// Pin, snooze, park (Labs: Session tools), pure: a long sidebar triaged
/// without closing anything. Pinned rows lead; a snoozed one is hidden until
/// its time and comes back unread; parked ones wait in their own fold. A
/// session that starts waiting on you leaves snooze and park
/// (`AgentSessionStore`). Only sessions Luna runs go on a shelf: a terminal's
/// row is the terminal's. Kept with the session (`SavedSession`).
enum SessionShelves {
    struct Shelf: Equatable, Sendable {
        var pinned = false
        var snoozedUntil: Date? = nil
        var parked = false
    }

    struct Layout: Equatable {
        var pinned: [SessionGroups.Row] = []
        var groups: [SessionGroups.Group] = []
        var snoozed: [SessionGroups.Row] = []
        /// When the first snoozed one comes back.
        var snoozedBack: Date? = nil
        var parked: [SessionGroups.Row] = []
    }

    enum Key: Equatable { case pin, snooze }

    nonisolated static func canShelve(_ row: SessionGroups.Row) -> Bool { row.isLunaRun }

    /// The sidebar's rows on their shelves, by row id.
    nonisolated static func arrange(_ groups: [SessionGroups.Group], shelves: [String: Shelf], now: Date) -> Layout {
        var l = Layout()
        for g in groups {
            var kept: [SessionGroups.Row] = []
            for row in g.rows {
                let shelf = canShelve(row) ? shelves[row.id] ?? Shelf() : Shelf()
                if let until = shelf.snoozedUntil, until > now {
                    l.snoozed.append(row)
                    l.snoozedBack = min(l.snoozedBack ?? until, until)
                } else if shelf.parked { l.parked.append(row) }
                else if shelf.pinned { l.pinned.append(row) }
                else { kept.append(row) }
            }
            if !kept.isEmpty { l.groups.append(SessionGroups.Group(id: g.id, title: g.title, branch: g.branch, rows: kept)) }
        }
        l.pinned.sort { $0.lastActivity > $1.lastActivity }
        l.parked.sort { $0.lastActivity > $1.lastActivity }
        return l
    }

    /// The rows ↑ and ↓ move through, as they show: pinned, the folders, the parked fold when open.
    nonisolated static func order(_ l: Layout, parkedOpen: Bool) -> [String] {
        l.pinned.map(\.id) + l.groups.flatMap(\.rows).map(\.id) + (parkedOpen ? l.parked.map(\.id) : [])
    }

    nonisolated static func move(_ from: String?, by step: Int, in order: [String]) -> String? {
        guard !order.isEmpty else { return nil }
        guard let from, let i = order.firstIndex(of: from) else { return order.first }
        return order[min(max(i + step, 0), order.count - 1)]
    }

    nonisolated static func key(_ character: Character) -> Key? {
        switch character.lowercased() {
        case "p": .pin
        case "s": .snooze
        default: nil
        }
    }

    /// The soonest snooze still to end: the one timer's moment.
    nonisolated static func nextWake(_ untils: [Date?], now: Date) -> Date? {
        untils.compactMap { $0 }.filter { $0 > now }.min()
    }

    /// S's choices: an hour, tomorrow at nine (and Custom…, the view's).
    nonisolated static func snoozeChoices(now: Date, calendar: Calendar = .current) -> [(label: String, until: Date)] {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        let nine = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
        return [("1 hour", now.addingTimeInterval(3600)), ("Tomorrow 9:00", nine)]
    }

    /// "Snoozed · 2 · back at 14:00"; another day: "back Tue 09:00".
    nonisolated static func snoozedLine(count: Int, back: Date?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let back else { return "Snoozed · \(count)" }
        let f = DateFormatter()
        f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = Locale(identifier: "en_GB")
        let today = calendar.isDate(back, inSameDayAs: now)
        f.dateFormat = today ? "HH:mm" : "EEE HH:mm"
        return "Snoozed · \(count) · back \(today ? "at " : "")\(f.string(from: back))"
    }

    nonisolated static func parkedLine(_ count: Int) -> String { "Parked · \(count)" }
}
