import Foundation

/// A meeting that starts before a focus session ends: Focus says so, using
/// the calendar it already has.
enum FocusConflict {
    static func meeting(endsAt: Date, events: [CalendarEventItem], now: Date = Date()) -> CalendarEventItem? {
        events.filter { !$0.isAllDay && $0.startDate > now && $0.startDate < endsAt }
            .min { $0.startDate < $1.startDate }
    }
}
