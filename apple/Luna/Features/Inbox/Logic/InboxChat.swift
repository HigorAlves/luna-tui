import Foundation

/// What the Inbox's rows share, pure: the priority's badge and Snooze's rows.
enum InboxChat {
    // MARK: - The badge

    /// The priority's badge, as drawn: P0 solid red, P1 red tint, P2 grey, P3 a fainter grey.
    struct Badge: Equatable, Sendable {
        enum Style: Equatable, Sendable { case solid, tint, grey, faint }
        let label: String
        let style: Style
    }

    nonisolated static func badge(_ p: ChatPriority?) -> Badge? {
        guard let p else { return nil }
        let style: Badge.Style = switch p {
        case .p0: .solid
        case .p1: .tint
        case .p2: .grey
        case .p3: .faint
        }
        return Badge(label: p.label, style: style)
    }

    /// Snooze's four, as the engine times them, with when each ends.
    struct SnoozeRow: Equatable, Identifiable, Sendable {
        let id: String
        let title: String
        let detail: String
        let until: Date
    }

    nonisolated static func snoozeRows(now: Date, calendar: Calendar = .current) -> [SnoozeRow] {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        return ChatItems.snoozeOptions(now: now, calendar: calendar).map { o in
            f.dateFormat = calendar.isDate(o.until, inSameDayAs: now) ? "HH:mm" : "EEE HH:mm"
            return SnoozeRow(id: o.label, title: o.label, detail: "until " + f.string(from: o.until), until: o.until)
        }
    }
}
