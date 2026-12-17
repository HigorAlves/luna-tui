import Testing
import Foundation
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The grouping, ordering and "what's next" logic, tested without EventKit —
/// those paths need a real store and a granted permission, so the service keeps
/// its decisions in pure statics that can be driven from fixtures.
struct CalendarServiceTests {

    private let cal = Calendar(identifier: .gregorian)

    private func at(_ day: Int, _ hour: Int, allDay: Bool = false,
                    title: String = "Event") -> CalendarEventItem {
        var c = DateComponents()
        c.year = 2026; c.month = 10; c.day = day; c.hour = hour
        let start = cal.date(from: c)!
        return CalendarEventItem(
            id: "\(day)-\(hour)-\(title)", title: title,
            startDate: start, endDate: start.addingTimeInterval(3600),
            isAllDay: allDay, colorHex: nil
        )
    }

    // MARK: - Grouping

    @Test func groupsEventsIntoOneEntryPerDay() {
        let days = CalendarService.groupedByDay(
            [at(1, 9), at(1, 14), at(3, 10)], calendar: cal
        )
        #expect(days.count == 2)
        #expect(days[0].events.count == 2)
        #expect(days[1].events.count == 1)
    }

    @Test func daysComeBackInChronologicalOrder() {
        let days = CalendarService.groupedByDay([at(5, 9), at(1, 9), at(3, 9)], calendar: cal)
        #expect(days.map { cal.component(.day, from: $0.date) } == [1, 3, 5])
    }

    @Test func allDayEventsSortAboveTimedOnesWithinADay() {
        let days = CalendarService.groupedByDay(
            [at(1, 9, title: "Standup"), at(1, 0, allDay: true, title: "Holiday")],
            calendar: cal
        )
        #expect(days[0].events.first?.title == "Holiday")
    }

    @Test func timedEventsSortByStartTime() {
        let days = CalendarService.groupedByDay(
            [at(1, 16, title: "Late"), at(1, 9, title: "Early")], calendar: cal
        )
        #expect(days[0].events.map(\.title) == ["Early", "Late"])
    }

    @Test func emptyInputProducesNoDays() {
        #expect(CalendarService.groupedByDay([], calendar: cal).isEmpty)
    }

    // MARK: - Next event

    @Test func nextEventSkipsOnesThatAlreadyFinished() {
        let now = at(3, 12).startDate
        let events = [at(1, 9), at(3, 15, title: "Next"), at(4, 9)]
        #expect(CalendarService.nextEvent(in: events, now: now)?.title == "Next")
    }

    @Test func anEventInProgressStillCountsAsNext() {
        let ongoing = at(3, 12)
        // Half an hour into a one-hour event.
        let now = ongoing.startDate.addingTimeInterval(1800)
        #expect(CalendarService.nextEvent(in: [ongoing], now: now)?.id == ongoing.id)
    }

    @Test func nextEventIsNilWhenEverythingIsPast() {
        let now = at(9, 0).startDate
        #expect(CalendarService.nextEvent(in: [at(1, 9), at(2, 9)], now: now) == nil)
    }


    // MARK: - Upcoming filter

    /// One instant for the fixtures and every call, so no call reads the clock again.
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func span(_ startOffset: TimeInterval, _ endOffset: TimeInterval,
                      title: String = "e") -> CalendarEventItem {
        CalendarEventItem(
            id: title, title: title,
            startDate: now.addingTimeInterval(startOffset),
            endDate: now.addingTimeInterval(endOffset),
            isAllDay: false, colorHex: nil
        )
    }

    /// The bug this pins: EventKit's predicate matches events *overlapping* the
    /// window, so a query from midnight returns last night's event that ran
    /// past it. It was rendering at the top of the list, struck through, under
    /// yesterday's date.
    @Test func upcomingDropsEventsThatAlreadyFinished() {
        let finished = span(-7200, -3600, title: "Sleep")
        let ahead = span(3600, 7200, title: "Standup")
        let result = CalendarService.upcoming([finished, ahead], now: now)
        #expect(result.map(\.title) == ["Standup"])
    }

    @Test func upcomingKeepsAnEventThatIsRunningNow() {
        let ongoing = span(-1800, 1800, title: "Workshop")
        #expect(CalendarService.upcoming([ongoing], now: now).map(\.title) == ["Workshop"])
    }

    @Test func upcomingIsSortedByStart() {
        let later = span(7200, 10800, title: "b")
        let sooner = span(3600, 5400, title: "a")
        #expect(CalendarService.upcoming([later, sooner], now: now).map(\.title) == ["a", "b"])
    }

    // MARK: - In progress

    @Test func inProgressIsTrueOnlyBetweenStartAndEnd() {
        #expect(CalendarService.isInProgress(span(-60, 60), now: now))
        #expect(!CalendarService.isInProgress(span(60, 120), now: now), "not started")
        #expect(!CalendarService.isInProgress(span(-120, -60), now: now), "already over")
    }

    // MARK: - Countdown

    @Test func countdownSaysNowForAnEventInProgress() {
        #expect(CalendarService.countdown(to: span(-60, 60), now: now) == "Now")
    }

    /// Rounding, not truncation. The elapsed microseconds between building the
    /// fixture and reading the clock make this 11 min 59.99 s, which truncated
    /// to "in 11 min" and made the test flaky.
    @Test func countdownUsesMinutesUnderAnHour() {
        #expect(CalendarService.countdown(to: span(720, 3000), now: now) == "in 12 min")
        // Deliberately off the .5 boundary: 90s sits exactly on it, so elapsed
        // microseconds flipped it between "in 1 min" and "in 2 min".
        #expect(CalendarService.countdown(to: span(105, 3000), now: now) == "in 2 min")
    }

    @Test func countdownRoundsDownToWholeHours() {
        // 2h50m out must not claim "in 3 h" — it has not been that long yet.
        let morning = cal.date(bySettingHour: 8, minute: 0, second: 0, of: now)!
        let event = CalendarEventItem(id: "e", title: "e", startDate: morning.addingTimeInterval(10200),
                                      endDate: morning.addingTimeInterval(12000), isAllDay: false, colorHex: nil)
        #expect(CalendarService.countdown(to: event, now: morning, calendar: cal) == "in 2 h")
    }

    @Test func countdownNamesTomorrowForAnEventPastMidnight() {
        let evening = cal.date(bySettingHour: 20, minute: 0, second: 0, of: now)!
        let start = cal.date(byAdding: .hour, value: 14, to: evening)!
        let event = CalendarEventItem(id: "e", title: "e", startDate: start,
                                      endDate: start.addingTimeInterval(3600), isAllDay: false, colorHex: nil)
        #expect(CalendarService.countdown(to: event, now: evening, calendar: cal) == "Tomorrow")
    }

    @Test func countdownBelowAMinuteDoesNotSayZero() {
        #expect(CalendarService.countdown(to: span(30, 3600), now: now) == "in <1 min")
    }

    // MARK: - Day lookup

    @Test func hasEventMatchesOnlyTheSameDay() {
        let events = [at(3, 9)]
        #expect(CalendarService.hasEvent(on: at(3, 20).startDate, in: events, calendar: cal))
        #expect(!CalendarService.hasEvent(on: at(4, 9).startDate, in: events, calendar: cal))
    }

    // MARK: - Presentation

    @Test func allDayEventsShowALabelRatherThanATime() {
        #expect(at(1, 0, allDay: true).shortTime == "ALL DAY")
        #expect(at(1, 9).shortTime != "ALL DAY")
    }

    /// `isPast` keys off the end date, so an event that started an hour ago but
    /// runs for two is still current — the row must not be struck through while
    /// the user is in the meeting.
    @Test func pastIsRelativeToTheEndNotTheStart() {
        func event(startOffset: TimeInterval, endOffset: TimeInterval) -> CalendarEventItem {
            CalendarEventItem(
                id: "x", title: "x",
                startDate: Date().addingTimeInterval(startOffset),
                endDate: Date().addingTimeInterval(endOffset),
                isAllDay: false, colorHex: nil
            )
        }
        #expect(event(startOffset: -7200, endOffset: -3600).isPast, "finished an hour ago")
        #expect(!event(startOffset: -3600, endOffset: 3600).isPast, "started an hour ago, still running")
        #expect(!event(startOffset: 3600, endOffset: 7200).isPast, "has not started")
    }

    // MARK: - Colour

    @Test func hexConversionRoundTripsThePrimaries() {
        #expect(CalendarService.hex(from: CGColor(red: 1, green: 0, blue: 0, alpha: 1)) == "#FF0000")
        #expect(CalendarService.hex(from: CGColor(red: 0, green: 1, blue: 0, alpha: 1)) == "#00FF00")
        #expect(CalendarService.hex(from: CGColor(red: 0, green: 0, blue: 1, alpha: 1)) == "#0000FF")
    }

    @Test func hexFallsBackRatherThanCrashingOnAnUnusableColor() {
        // A pattern or unsupported space has no component array.
        let grey = CGColor(gray: 0.5, alpha: 1)
        let hex = CalendarService.hex(from: grey)
        #expect(hex.hasPrefix("#") && hex.count == 7)
    }

    // MARK: - Access state

    @Test func onlyNotDeterminedCanStillPrompt() {
        #expect(CalendarAccessState.notDetermined.canRequest)
        #expect(!CalendarAccessState.denied.canRequest)
        #expect(!CalendarAccessState.restricted.canRequest)
        #expect(!CalendarAccessState.authorized.canRequest)
    }
}
