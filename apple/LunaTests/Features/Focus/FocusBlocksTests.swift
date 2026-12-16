import Testing
import Foundation
import SwiftData
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Focus on the day (docs/design/island/island-redesign.html, "Focus" · on the
/// day): Plan my day's focus blocks around the meetings, enough for the
/// goal; what the timelines draw in focus red; the notch's offer as a kept
/// block begins.
@MainActor
@Suite(.serialized)
struct FocusBlocksTests {
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private func at(_ h: Int, _ m: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: h, minute: m))!
    }

    private func event(_ id: String, _ h: Int, _ m: Int, minutes: Int) -> CalendarEventItem {
        CalendarEventItem(id: id, title: id, startDate: at(h, m), endDate: at(h, m).addingTimeInterval(Double(minutes) * 60),
                          isAllDay: false, colorHex: "#3B82F6")
    }

    @Test func blocksFillTheGapsUntilTheGoalIsMet() {
        // 9–10 a meeting, 10:30–11 another: 25-minute focus on a 15-minute grid is 30.
        let blocks = FocusBlocks.plan(needed: 90, focusMinutes: 25, busy: [(540, 600), (630, 660)], from: 540, to: 1140,
                                      snap: 15, taskId: nil)
        #expect(blocks.map(\.start) == [600, 660, 705], "the half-hour gap, then after the second meeting, a break between")
        #expect(blocks.allSatisfy { $0.minutes == 30 })
        #expect(FocusBlocks.plan(needed: 0, focusMinutes: 25, busy: [], from: 540, to: 1140, snap: 15, taskId: nil).isEmpty)
    }

    @Test func suggestionsCountWhatIsDoneAndKept() {
        var b = Board()
        b.settings.dayStartsAt = 9 * 60
        b.focusBlocks = [BoardFocusBlock(day: "2026-11-02", startMinute: 14 * 60, minutes: 30)]
        let s = FocusBlocks.suggest(board: b, today: "2026-11-02", events: [event("Standup", 9, 0, minutes: 30)], taskBlocks: [],
                                    goalMinutes: 120, focusedMinutes: 30, focusMinutes: 25, now: at(9), calendar: calendar)
        #expect(s.reduce(0) { $0 + $1.minutes } == 60, "120 less 30 done less 30 kept")
        #expect(s.first?.start == 9 * 60 + 30, "after the standup")
        #expect(FocusBlocks.suggest(board: b, today: "2026-11-02", events: [], taskBlocks: [], goalMinutes: 0, focusedMinutes: 0,
                                    focusMinutes: 25, now: at(9), calendar: calendar).isEmpty, "no goal, no blocks")
    }

    @Test func keepingSkipsABlockOverOneKept() {
        var b = Board()
        b.focusBlocks = [BoardFocusBlock(day: "2026-11-02", startMinute: 600, minutes: 30),
                         BoardFocusBlock(day: "2026-10-01", startMinute: 600, minutes: 30)]
        let kept = FocusBlocks.keep([.init(start: 615, minutes: 30, taskId: nil), .init(start: 700, minutes: 30, taskId: nil)], on: "2026-11-02", in: &b)
        #expect(b.focusBlocks.map(\.startMinute).sorted() == [600, 700], "the overlap left out, the old day's block gone")
        #expect(kept == b.focusBlocks.filter { $0.startMinute == 700 }.map(\.id), "what was kept, for Plan my day's Undo")
    }

    @Test func theTimelinesDrawDoneKeptAndSuggested() {
        var b = Board()
        let ticket = UUID()
        b.focusBlocks = [BoardFocusBlock(day: "2026-11-02", startMinute: 660, minutes: 30, taskId: ticket)]
        let spans = [FocusBlocks.Span(start: at(9, 30), end: at(9, 55))]
        let items = FocusBlocks.items(day: "2026-11-02", board: b, spans: spans, suggestions: [.init(start: 780, minutes: 30, taskId: nil)],
                                      calendar: calendar)
        #expect(items.map(\.kind) == [.done, .kept, .suggested])
        #expect(items[0].start == 570 && items[0].end == 595 && items[1].taskId == ticket)
        let strip = FocusBlocks.strip(items, on: at(0), calendar: calendar)
        #expect(strip.map(\.kind) == [.focus, .focus, .suggestion])
        #expect(strip[1].start == at(11) && strip[1].end == at(11, 30))
        #expect(FocusBlocks.goalLine(focusedMinutes: 75, goalMinutes: 120) == "Focus 1 h 15 m of 2 h goal")
    }

    /// A focus past midnight is split there: each day draws its own part,
    /// never a minute's sliver.
    @Test func aFocusPastMidnightIsSplitThere() {
        let late = FocusBlocks.Span(start: at(23, 30), end: at(23, 30).addingTimeInterval(3600))
        let today = FocusBlocks.items(day: "2026-11-02", board: Board(), spans: [late], calendar: calendar)
        #expect(today.map(\.start) == [23 * 60 + 30] && today.map(\.end) == [24 * 60], "to midnight, not 1 m")
        let tomorrow = FocusBlocks.items(day: "2026-11-03", board: Board(), spans: [late], calendar: calendar)
        #expect(tomorrow.map(\.start) == [0] && tomorrow.map(\.end) == [30], "the rest from midnight on")
        let strip = FocusBlocks.strip(today, on: at(0), calendar: calendar)
        #expect(strip.first?.end == at(0).addingTimeInterval(86_400), "drawn to the day's end")
    }

    /// The strip reads minutes on the wall clock, as the rest of Today does:
    /// 10:00 on the day the clocks go back is 10:00, not midnight plus ten hours.
    @Test func theStripReadsTheWallClockOnADayTheClocksChange() {
        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = TimeZone(identifier: "America/New_York")!
        let dayStart = ny.date(from: DateComponents(year: 2026, month: 11, day: 1))!
        let ten = ny.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 10))!
        let strip = FocusBlocks.strip([.init(id: "k", kind: .kept, start: 600, end: 630)], on: dayStart, calendar: ny)
        #expect(strip.first?.start == ten)
    }

    @Test func aKeptBlockIsOneOfTheClocksBoundaries() {
        var b = Board()
        b.settings.rituals = false
        let block = BoardFocusBlock(day: "2026-11-02", startMinute: 14 * 60, minutes: 30)
        b.focusBlocks = [block]
        let boundaries = PlanClock.boundaries(board: b, today: "2026-11-02", now: at(9), calendar: calendar)
        #expect(boundaries.contains { $0.kind == .focusStarts(block.id) && $0.at == at(14) })
        #expect(PlanClock.nudge(for: boundaries.first { $0.kind == .focusStarts(block.id) }!, board: b, now: at(14), calendar: calendar) == nil,
                "the offer is the Focus tab's, not a line")
        #expect(PlanSay.offerMatters(block, today: "2026-11-02", now: at(14, 10), calendar: calendar))
        #expect(!PlanSay.offerMatters(block, today: "2026-11-02", now: at(14, 30), calendar: calendar), "over: never offered late")
    }

    @Test func anOfferPicksItsTicketAndNeverPairs() {
        let session = FocusSession(engine: PomodoroEngine(history: nil))
        session.pairOn = true
        let ticket = UUID()
        session.offer(BoardFocusBlock(day: "2026-11-02", startMinute: 600, minutes: 30, taskId: ticket))
        #expect(session.chosenTicket == ticket && !session.pairOn && session.offered?.taskId == ticket)
    }

    @Test func blocksRideTheBoardsStateAndAnOlderOneReadsEmpty() throws {
        var b = Board()
        b.focusBlocks = [BoardFocusBlock(day: "2026-11-02", startMinute: 600, minutes: 30)]
        let read = try JSONDecoder().decode(Board.self, from: JSONEncoder().encode(b))
        #expect(read.focusBlocks == b.focusBlocks)
        #expect(try JSONDecoder().decode(Board.self, from: Data("{}".utf8)).focusBlocks.isEmpty)
    }

    @Test func theHistorysSpansAreItsSessionsOnTheClock() throws {
        let now = at(12)
        let records = [FocusSessionRecord(deviceId: "d", day: "2026-11-02", endedAt: at(10), minutes: 25),
                       FocusSessionRecord(deviceId: "d", day: "2026-10-01", endedAt: at(10).addingTimeInterval(-30 * 86_400), minutes: 25),
                       FocusSessionRecord(deviceId: "d", day: "2026-11-02", endedAt: .distantPast, minutes: 90, count: 3)]
        #expect(FocusHistory.spans(records, now: now) == [FocusBlocks.Span(start: at(9, 35), end: at(10))])
    }

    @Test func thePlansBannerNamesTheFocus() {
        #expect(TimeboxRail.bannerWords(DayPlanner.Proposal(blocks: [], leftOver: [], focus: [.init(start: 600, minutes: 30, taskId: nil)])) == "focus 30m")
        #expect(TimeboxRail.bannerWords(DayPlanner.Proposal(blocks: [], leftOver: [])) == "0 blocks · 0m")
    }
}
