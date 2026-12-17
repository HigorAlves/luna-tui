import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Focus warns when a meeting starts before the session ends.
@Suite
struct FocusConflictTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func event(_ title: String, inMinutes m: Double, allDay: Bool = false) -> CalendarEventItem {
        let start = now.addingTimeInterval(m * 60)
        return CalendarEventItem(id: title, title: title, startDate: start, endDate: start.addingTimeInterval(1800),
                                 isAllDay: allDay, colorHex: nil)
    }

    @Test func aMeetingBeforeTheEndIsAConflict() {
        let ends = now.addingTimeInterval(18 * 60)
        #expect(FocusConflict.meeting(endsAt: ends, events: [event("Review", inMinutes: 40), event("Standup", inMinutes: 12)],
                                      now: now)?.title == "Standup")
    }

    @Test func meetingsAfterTheEndRunningOnesAndAllDayOnesAreNot() {
        let ends = now.addingTimeInterval(18 * 60)
        #expect(FocusConflict.meeting(endsAt: ends, events: [event("Later", inMinutes: 30)], now: now) == nil)
        #expect(FocusConflict.meeting(endsAt: ends, events: [event("Already on", inMinutes: -5)], now: now) == nil)
        #expect(FocusConflict.meeting(endsAt: ends, events: [event("Holiday", inMinutes: 1, allDay: true)], now: now) == nil)
    }
}
