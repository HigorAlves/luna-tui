import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The Calendar tab: the next event, then the shape of the day
/// (docs/design/island/island-redesign.html, "Calendar").
@Suite
struct CalendarTabTests {

    /// A fixed calendar and zone, so no host setting decides a day.
    private let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private var now: Date { cal.date(bySettingHour: 9, minute: 52, second: 0, of: Date(timeIntervalSince1970: 1_800_000_000))! }

    private func event(_ title: String, at hour: Double, length: Double = 0.5, dayOffset: Int = 0, allDay: Bool = false) -> CalendarEventItem {
        let day = cal.date(byAdding: .day, value: dayOffset, to: cal.startOfDay(for: now))!
        let start = allDay ? day : day.addingTimeInterval(hour * 3600)
        return CalendarEventItem(id: title, title: title, startDate: start,
                                 endDate: allDay ? day.addingTimeInterval(86400) : start.addingTimeInterval(length * 3600),
                                 isAllDay: allDay, colorHex: "#60A5FA")
    }

    // MARK: - Hero

    /// An all-day event in progress used to take the hero as "NOW · All day".
    @Test func allDayEventsNeverTakeTheHero() {
        let birthday = event("Birthday", at: 0, allDay: true)
        let standup = event("Standup", at: 10, length: 0.25)
        #expect(CalendarService.hero(in: [birthday, standup], now: now)?.title == "Standup")
        #expect(CalendarService.hero(in: [birthday], now: now) == nil)
    }

    @Test func aRunningEventIsTheHeroWithItsProgress() {
        let review = event("Review", at: 9.5, length: 1)
        #expect(CalendarService.hero(in: [review], now: now)?.title == "Review")
        let p = CalendarService.progress(of: review, now: now) ?? -1
        #expect(abs(p - (22.0 / 60.0)) < 0.001)
        #expect(CalendarService.progress(of: event("Later", at: 12), now: now) == nil)
    }

    @Test func soonMeansWithinTenMinutes() {
        #expect(CalendarService.isSoon(event("Standup", at: 10), now: now), "8 min away")
        #expect(!CalendarService.isSoon(event("Lunch", at: 12), now: now))
    }

    // MARK: - The day

    @Test func theTimelineSpansNineToSixWithANowLine() {
        let t = CalendarService.timeline(of: [event("Standup", at: 10, length: 0.25), event("Review", at: 12, length: 1)], now: now, calendar: cal)
        #expect(t.startHour == 9 && t.endHour == 18)
        #expect(t.blocks.count == 2)
        #expect(abs(t.blocks[0].start - (1.0 / 9.0)) < 0.001)
        #expect(abs((t.now ?? -1) - ((52.0 / 60.0) / 9.0)) < 0.001)
    }

    @Test func theTimelineGrowsToFitAnEarlyOrLateEvent() {
        let t = CalendarService.timeline(of: [event("Early", at: 7.5), event("Late", at: 19, length: 1)], now: now, calendar: cal)
        #expect(t.startHour == 7 && t.endHour == 20)
    }

    @Test func theTimelineLeavesOutAllDayAndOtherDays() {
        let t = CalendarService.timeline(of: [event("Birthday", at: 0, allDay: true), event("Tomorrow", at: 10, dayOffset: 1)], now: now, calendar: cal)
        #expect(t.blocks.isEmpty)
    }

    @Test func theListShowsTheNextTwoAfterTheHero() {
        let events = [event("Standup", at: 10, length: 0.25), event("Review", at: 12), event("1:1", at: 14.5),
                      event("Planning", at: 16), event("Tomorrow", at: 10, dayOffset: 1)]
        let hero = CalendarService.hero(in: events, now: now)
        #expect(CalendarService.following(hero, in: events, now: now, calendar: cal).map(\.title) == ["Review", "1:1"])
    }

    @Test func tomorrowsFirstFillsAnEmptyAfternoon() {
        let events = [event("Standup", at: 10, length: 0.25), event("Planning", at: 10, dayOffset: 1), event("Later", at: 15, dayOffset: 1)]
        let hero = CalendarService.hero(in: events, now: now)
        #expect(CalendarService.following(hero, in: events, now: now, calendar: cal).map(\.title) == ["Planning"])
    }
}
