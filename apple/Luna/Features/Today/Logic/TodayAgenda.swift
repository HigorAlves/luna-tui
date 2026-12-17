import Foundation
import LunaDesign

/// The block under way now: a timeboxed task, from its start to its end.
/// `PlanClock` sets it at each boundary; the closed island's rung reads it.
struct PlanNow: Equatable, Sendable {
    let taskId: UUID
    let title: String
    let start: Date
    let end: Date
}

/// Something the buddy says about the plan: a timebox starting, something
/// due, a ritual's hour. Held like GitHub's messages (`PlanSay`).
struct PlanNudge: Equatable, Identifiable, Sendable {
    enum Kind: Equatable, Sendable { case timebox, due, planning, shutdown, budget }
    var id = UUID()
    let kind: Kind
    let text: String
    var detail: String? = nil
    var taskId: UUID? = nil
    /// The day it is about: a line held past midnight is not said the next day.
    var day: String? = nil
    /// When it stops being worth saying: a timebox's end, noon for planning.
    var until: Date? = nil
}

/// The Today tab's rows, pure: today's open tasks and the day's events,
/// in the order they come, with now first.
enum TodayAgenda {
    struct Item: Identifiable, Equatable, Sendable {
        enum Kind: Equatable, Sendable { case task, event }
        enum When: Equatable, Sendable { case now, at(Date), anytime }
        let id: String
        let kind: Kind
        let title: String
        let when: When
        var detail: String? = nil
        var taskId: UUID? = nil
        var joinURL: URL? = nil
        var estimate: Int? = nil
        /// When its block or event begins and ends; nil for a task with no time.
        var start: Date? = nil
        var end: Date? = nil
        /// The event's calendar colour.
        var colorHex: String? = nil
        /// A task whose plan waits on your Approve (`BoardLogic.readyForApproval`).
        var waitsOnYou = false
        /// The event itself, for Join and Open in Calendar.
        var event: CalendarEventItem? = nil
    }

    struct Summary: Equatable, Sendable {
        var left: Int
        var minutesLeft: Int
        var doneMinutes: Int
        var planned: Int
        var limit: Int
    }

    /// Now first (a timebox or event under way), then what is timed, then the
    /// rest of the tasks put on today, whatever their column. Past events drop off.
    /// A card carried from an earlier day has no time today (`TodayPlan.isTimed`);
    /// times are the wall clock's, whatever the clocks did overnight.
    nonisolated static func items(board: Board, today: String, events: [CalendarEventItem], now: Date = Date(),
                                  calendar: Calendar = .current) -> [Item] {
        let tasks = BoardLogic.tasks(onDay: today, of: board, today: today).filter { !$0.isDone }
        let snap = board.settings.snapMinutes
        var timed: [(Date, Item)] = []
        var untimed: [Item] = []
        // The day's own order (`BoardLogic.tasks(onDay:)`), as the user dragged it.
        for t in tasks {
            let detail = [t.estimateMinutes.map { BoardLogic.duration(minutes: $0) }, t.labels.first].compactMap { $0 }.joined(separator: " · ")
            if TodayPlan.isTimed(t, on: today), let m = t.startMinute, let finish = TodayPlan.end(t, snap: snap) {
                let at = TodayPlan.date(minute: m, of: now, calendar: calendar)
                let end = TodayPlan.date(minute: finish, of: now, calendar: calendar)
                guard end > now || at > now else {
                    // A timebox whose time passed stays a task for today, untimed.
                    untimed.append(Item(id: t.id.uuidString, kind: .task, title: t.title, when: .anytime, detail: detail.isEmpty ? nil : detail,
                                        taskId: t.id, estimate: t.estimateMinutes, waitsOnYou: BoardLogic.readyForApproval(t)))
                    continue
                }
                timed.append((at, Item(id: t.id.uuidString, kind: .task, title: t.title, when: at <= now ? .now : .at(at),
                                       detail: detail.isEmpty ? nil : detail, taskId: t.id, estimate: t.estimateMinutes,
                                       start: at, end: end, waitsOnYou: BoardLogic.readyForApproval(t))))
            } else {
                untimed.append(Item(id: t.id.uuidString, kind: .task, title: t.title, when: .anytime, detail: detail.isEmpty ? nil : detail,
                                    taskId: t.id, estimate: t.estimateMinutes, waitsOnYou: BoardLogic.readyForApproval(t)))
            }
        }
        for e in events where !e.isAllDay && calendar.isDate(e.startDate, inSameDayAs: now) && e.endDate > now {
            let minutes = Int(e.endDate.timeIntervalSince(e.startDate) / 60)
            timed.append((e.startDate, Item(id: eventID(e), kind: .event, title: e.title, when: e.startDate <= now ? .now : .at(e.startDate),
                                            detail: "Calendar · \(BoardLogic.duration(minutes: minutes))", joinURL: e.joinURL,
                                            start: e.startDate, end: e.endDate, colorHex: e.colorHex, event: e)))
        }
        return timed.sorted { $0.0 < $1.0 }.map(\.1) + untimed
    }

    /// An event's row id, the one its headline leaves out of the rows.
    nonisolated static func eventID(_ e: CalendarEventItem) -> String { "event-\(e.id)" }

    nonisolated static func summary(board: Board, today: String, calendar: Calendar = .current) -> Summary {
        let onDay = BoardLogic.tasks(onDay: today, of: board, today: today)
        let finished = board.tasks.filter { t in t.isDone && t.day != today && (t.completedAt.map { BoardLogic.dayKey($0, calendar: calendar) == today } ?? false) }
        let all = onDay + finished
        let left = all.filter { !$0.isDone }
        return Summary(left: left.count, minutesLeft: BoardLogic.plannedMinutes(left, labels: board.labels),
                       doneMinutes: all.filter(\.isDone).reduce(0) { $0 + $1.actualSeconds / 60 },
                       planned: BoardLogic.plannedMinutes(onDay, labels: board.labels), limit: board.settings.workdayMinutes)
    }

    /// The block under way at `now`, if a timeboxed task's time holds it:
    /// from its start to its end on the wall clock, its length the timeline's.
    nonisolated static func current(board: Board, today: String, now: Date = Date(), calendar: Calendar = .current) -> PlanNow? {
        let snap = board.settings.snapMinutes
        return board.tasks.filter { TodayPlan.isTimed($0, on: today) && !$0.isDone }
            .compactMap { t -> PlanNow? in
                guard let m = t.startMinute, let finish = TodayPlan.end(t, snap: snap) else { return nil }
                let s = TodayPlan.date(minute: m, of: now, calendar: calendar), e = TodayPlan.date(minute: finish, of: now, calendar: calendar)
                return s <= now && now < e ? PlanNow(taskId: t.id, title: t.title, start: s, end: e) : nil
            }
            .min { latestFirst(($0.start, $0.taskId.uuidString), ($1.start, $1.taskId.uuidString)) }
    }

    /// The one rule for which block is "now" when several are under way: the
    /// one begun last, ties by id. The rung (`current`) and Today's headline
    /// (`nowBlock`) both pick by it, so a click on the rung lands on what it showed.
    nonisolated static func latestFirst(_ a: (Date, String), _ b: (Date, String)) -> Bool {
        a.0 != b.0 ? a.0 > b.0 : a.1 < b.1
    }

    /// The block Today leads with while something is under way: the timebox
    /// the rung shows (`current`'s pick), else the event begun last.
    nonisolated static func nowBlock(_ items: [Item]) -> Item? {
        let under = items.filter { $0.when == .now && $0.start != nil && $0.end != nil }
        func pick(_ kind: Item.Kind) -> Item? {
            under.filter { $0.kind == kind }
                .min { latestFirst(($0.start!, $0.taskId?.uuidString ?? $0.id), ($1.start!, $1.taskId?.uuidString ?? $1.id)) }
        }
        return pick(.task) ?? pick(.event)
    }
}

// MARK: - The Today tab, as the notch draws it (NotchToday)

extension TodayAgenda {
    /// What leads the Today tab's left card, a Live Activity's headline.
    enum Headline: Equatable, Sendable {
        /// A meeting inside ten minutes, or begun within them: it takes the
        /// card, with Join first. The same meeting the closed rung counts down.
        case meeting(Meeting)
        /// A block under way: a timebox, or an event, with the time left.
        case now(Block)
        /// Nothing under way: what comes next, timed or not.
        case next(Item)
        /// Nothing left today: the day in numbers, and tomorrow.
        case dayDone(DayDone)
        /// Nothing on the board or the calendar today, and nothing done.
        case nothingPlanned
    }

    struct Meeting: Equatable, Sendable {
        let event: CalendarEventItem
        /// Minutes until it starts, rounded up; 0 once it has begun.
        let minutes: Int
    }

    struct Block: Equatable, Sendable {
        let item: Item
        let start: Date
        let end: Date

        /// Minutes left, rounded up: "48 m left".
        func minutesLeft(at now: Date) -> Int { max(0, Int((end.timeIntervalSince(now) / 60).rounded(.up))) }
        /// How far through it is, 0…1.
        func progress(at now: Date) -> Double {
            let total = end.timeIntervalSince(start)
            return total > 0 ? min(1, max(0, now.timeIntervalSince(start) / total)) : 0
        }
    }

    struct DayDone: Equatable, Sendable {
        /// Tasks finished today.
        var done: Int
        var focusedMinutes: Int
        /// Open tasks still on today: tomorrow's, when rollover is on.
        var rollsOver: Int
        /// Tomorrow's first timed meeting.
        var tomorrowEvent: CalendarEventItem?
        /// Tomorrow's first task: one rolling over from today, else tomorrow's own first.
        var tomorrowTask: TomorrowTask?
        /// Rollover is on (Settings → Machine → Tickets & Planner): what is left moves to tomorrow.
        var rolls = true
    }

    /// The day-done card's word for what is left: it rolls over, or with
    /// rollover off it stays left open.
    nonisolated static func leftLabel(_ d: DayDone) -> String { d.rolls ? "rolls over" : "left open" }

    struct TomorrowTask: Equatable, Sendable {
        let title: String
        /// Its timebox tomorrow, when it has one.
        var at: Date? = nil
        var rolled = false
        var estimate: Int? = nil
    }

    /// The meeting that takes the headline: the next timed event starting
    /// inside ten minutes, or begun within them — the closed rung's rule
    /// (`CompactRung.meetingLead`), so a click on that rung lands on it.
    nonisolated static func meetingSoon(_ events: [CalendarEventItem], now: Date) -> Meeting? {
        guard let next = CalendarService.comingUp(events, now: now).first,
              next.startDate.timeIntervalSince(now) <= CompactRung.meetingLead else { return nil }
        return Meeting(event: next, minutes: Int((max(0, next.startDate.timeIntervalSince(now)) / 60).rounded(.up)))
    }

    /// The headline, from the day's rows (`items`): a meeting soon wins, then
    /// the block under way, then what's next. The day is done once nothing
    /// timed is ahead and no task is left, or the shutdown hour has passed;
    /// what is left then rolls over.
    nonisolated static func headline(items: [Item], board: Board, today: String, events: [CalendarEventItem],
                                     focusedMinutes: Int, now: Date = Date(), calendar: Calendar = .current) -> Headline {
        if let m = meetingSoon(events, now: now) { return .meeting(m) }
        if let i = nowBlock(items), let s = i.start, let e = i.end { return .now(Block(item: i, start: s, end: e)) }
        let ahead = items.contains { if case .at = $0.when { true } else { false } }
        let shutdown = TodayPlan.date(minute: board.settings.shutdownAt, of: now, calendar: calendar)
        guard ahead || (!items.isEmpty && now < shutdown) else {
            let d = dayDone(board: board, today: today, events: events, focusedMinutes: focusedMinutes, now: now, calendar: calendar)
            return items.isEmpty && d.done == 0 && d.focusedMinutes == 0 ? .nothingPlanned : .dayDone(d)
        }
        return .next(items.first { if case .at = $0.when { true } else { false } } ?? items[0])
    }

    nonisolated static func dayDone(board: Board, today: String, events: [CalendarEventItem], focusedMinutes: Int,
                                    now: Date = Date(), calendar: Calendar = .current) -> DayDone {
        let done = board.tasks.filter { t in t.completedAt.map { BoardLogic.dayKey($0, calendar: calendar) == today } ?? false }
        let open = BoardLogic.tasks(onDay: today, of: board, today: today).filter { !$0.isDone }
        let tomorrow = BoardLogic.day(today, plus: 1, calendar: calendar)
        let tomorrowDate = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        let event = events.filter { !$0.isAllDay && calendar.isDate($0.startDate, inSameDayAs: tomorrowDate) }
            .min { $0.startDate < $1.startDate }
        var task: TomorrowTask?
        let rolls = board.settings.rollover
        if rolls, let t = open.first {
            task = TomorrowTask(title: t.title, rolled: true, estimate: t.estimateMinutes)
        } else {
            let theirs = BoardLogic.tasks(onDay: tomorrow, of: board, today: today).filter { !$0.isDone }
            let first = theirs.filter { $0.startMinute != nil }.min { $0.startMinute! < $1.startMinute! } ?? theirs.first
            task = first.map { t in
                TomorrowTask(title: t.title, at: t.startMinute.map { TodayPlan.date(minute: $0, of: tomorrowDate, calendar: calendar) },
                             estimate: t.estimateMinutes)
            }
        }
        return DayDone(done: done.count, focusedMinutes: focusedMinutes, rollsOver: open.count, tomorrowEvent: event, tomorrowTask: task,
                       rolls: rolls)
    }

    /// The rows under the headline: the day's, less the one it leads with.
    nonisolated static func rest(_ items: [Item], after headline: Headline) -> [Item] {
        switch headline {
        case .meeting(let m): items.filter { $0.id != eventID(m.event) }
        case .now(let b): items.filter { $0.id != b.item.id }
        case .next(let i): items.filter { $0.id != i.id }
        case .dayDone, .nothingPlanned: []
        }
    }

    // MARK: Rows, time-led

    /// One row of Next up: its time, its mark, its words and its one action.
    struct Row: Equatable, Identifiable, Sendable {
        enum Mark: Equatable, Sendable { case event(hex: String?), task, now }
        enum Action: Equatable, Sendable {
            /// A meeting's link: blue, for calendar.
            case join(CalendarEventItem)
            /// An event with no link.
            case openInCalendar(CalendarEventItem)
            case focus(UUID, minutes: Int?)
            /// A plan waits on you.
            case approve(UUID)
            case done(UUID)
        }
        let id: String
        let time: String
        let mark: Mark
        let title: String
        var detail: String?
        var action: Action?
    }

    nonisolated static func row(_ item: Item, now: Date = Date()) -> Row {
        let isNow = item.when == .now
        let time: String = switch item.when {
        case .now: "now"
        case .at(let d): clock(d)
        case .anytime: "today"
        }
        let ends = item.end.map { "ends " + clock($0) }
        switch item.kind {
        case .event:
            let length = item.start.flatMap { s in item.end.map { Inbox.span($0.timeIntervalSince(s)) } }
            var detail = length
            if isNow { detail = ends }
            else if let s = item.start, s.timeIntervalSince(now) < 3600 {
                detail = [inMinutes(s.timeIntervalSince(now)), length].compactMap { $0 }.joined(separator: " · ")
            }
            let action: Row.Action? = item.event.map { $0.joinURL != nil ? .join($0) : .openInCalendar($0) }
            return Row(id: item.id, time: time, mark: isNow ? .now : .event(hex: item.colorHex), title: item.title, detail: detail, action: action)
        case .task:
            guard let id = item.taskId else { return Row(id: item.id, time: time, mark: .task, title: item.title, detail: item.detail) }
            if item.waitsOnYou {
                return Row(id: item.id, time: time, mark: isNow ? .now : .task, title: item.title, detail: "plan waits on you", action: .approve(id))
            }
            if isNow { return Row(id: item.id, time: time, mark: .now, title: item.title, detail: ends, action: .done(id)) }
            let detail = [item.estimate.map { Inbox.span(Double($0) * 60) }, item.detail.flatMap(labelPart)].compactMap { $0 }
            return Row(id: item.id, time: time, mark: .task, title: item.title,
                       detail: detail.isEmpty ? nil : detail.joined(separator: " · "), action: .focus(id, minutes: item.estimate))
        }
    }

    /// The label in an item's detail ("45m · Ship" → "Ship"); the estimate is told in the row's own words.
    nonisolated private static func labelPart(_ detail: String) -> String? {
        let parts = detail.components(separatedBy: " · ")
        return parts.count > 1 ? parts.last : (parts.first.map { $0.first?.isNumber == true ? nil : $0 } ?? nil)
    }

    /// What runs a block, in words: its agent, then its phase when its
    /// harness says one ("Claude Code · phase 3 of 5"); with no run, the task's own.
    nonisolated static func runnerLine(run: BoardRun?, detail: String?) -> String {
        guard let run else { return detail ?? "Timeboxed" }
        if let i = run.phaseIndex, let n = run.totalPhases, n > 0 { return "\(run.kind.displayName) · phase \(i) of \(n)" }
        return "\(run.kind.displayName) · \(run.phase ?? "working")"
    }

    /// "in 12 m": how long until something starts, in whole minutes rounded
    /// up — the closed rung's count — and a minute at least. To the second
    /// first, so a clock a hair past the minute does not add one.
    nonisolated static func inMinutes(_ seconds: TimeInterval) -> String {
        "in " + Inbox.span(max(1, (seconds.rounded() / 60).rounded(.up)) * 60)
    }

    /// A time of day, short: "11:30".
    nonisolated static func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    // MARK: The strip

    /// The day as a strip (`NotchMiniTimeline`): today's events filled, its
    /// timeboxes outlined, over the workday stretched to hold them.
    struct Strip: Equatable, Sendable {
        var blocks: [NotchMiniTimeline.Block]
        let from: Date
        let to: Date
    }

    /// `extra` are blocks drawn beside these (focus, `FocusBlocks.strip`):
    /// the bounds hold them too, and now, so focus outside the workday and
    /// the now line after hours stay on the strip.
    nonisolated static func strip(board: Board, today: String, events: [CalendarEventItem], extra: [NotchMiniTimeline.Block] = [],
                                  now: Date = Date(), calendar: Calendar = .current) -> Strip {
        var blocks: [NotchMiniTimeline.Block] = []
        for e in events where !e.isAllDay && calendar.isDate(e.startDate, inSameDayAs: now) {
            blocks.append(.init(id: eventID(e), kind: .event(hex: e.colorHex ?? NotchInk.calendar), start: e.startDate, end: e.endDate))
        }
        let snap = board.settings.snapMinutes
        for t in board.tasks where TodayPlan.isTimed(t, on: today) {
            guard let m = t.startMinute, let finish = TodayPlan.end(t, snap: snap) else { continue }
            blocks.append(.init(id: t.id.uuidString, kind: .task, start: TodayPlan.date(minute: m, of: now, calendar: calendar),
                                end: TodayPlan.date(minute: finish, of: now, calendar: calendar)))
        }
        let all = blocks + extra
        let opens = TodayPlan.date(minute: board.settings.dayStartsAt, of: now, calendar: calendar)
        let closes = TodayPlan.date(minute: board.settings.dayEndsAt, of: now, calendar: calendar)
        let from = min(opens, now, all.map(\.start).min() ?? opens)
        let to = max(closes, now, all.map(\.end).max() ?? closes)
        // The extra blocks last, drawn over the rest.
        return Strip(blocks: blocks.sorted { $0.start < $1.start } + extra, from: from, to: to)
    }
}
