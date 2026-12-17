import Foundation
import BuddyEngine
import LunaDesign

/// One line of Home's Up next.
struct UpNextLine: Equatable {
    enum Kind: Equatable {
        case event, failingChecks, reviews, readyToMerge, limit, focus, integration(Integration), writingRecap, desk, plan, waitingTicket
        /// An approved ticket ready to start.
        case readyTicket
    }
    /// Where pressing the line goes — or, for a desk, what it does: puts it
    /// back, or the windows as they were before focus.
    enum Destination: Equatable {
        case tab(IslandTab), integration(Integration), coach, desk(UUID), restoreBeforeFocus, board(UUID?), plan
        /// The board's Inbox in Luna's window: what needs you, acted on in place.
        case inbox
        /// Git in Luna's window, on Review requested, this pull request picked.
        case git(URL?)
        /// Git on Ready to merge, this pull request picked: Merge is the sheet's, after its confirmation.
        case gitReady(URL)
    }
    /// An SF Symbol, or an integration's glyph from the asset catalogue.
    enum Icon: Equatable { case symbol(String), asset(String) }

    let kind: Kind
    let icon: Icon
    /// The glyph's colour: the meaning's own (a calendar's colour, the error
    /// red), or nil for the quiet grey.
    let colorHex: String?
    let text: String
    let detail: String
    /// A percentage to draw as a small meter before `detail`.
    var meter: Int? = nil
    let destination: Destination
    /// What leads the line, NotchHome's time column: "11:30", "52 m", "today", "5 h".
    var lead: String = ""
    /// The mark after the lead; none draws the line's icon.
    var mark: NotchTimeMark = .none
    /// Its one action, at the line's end; nil, and a click on the line opens where it lives.
    var action: Action? = nil

    /// A line's one action (NotchHome: Join, Approve, Start, Open ↗).
    enum Action: Equatable {
        /// A meeting's link: blue, for calendar.
        case join(CalendarEventItem)
        case openInCalendar(CalendarEventItem)
        /// The most pressing approved ticket: Start, only ever from the click.
        case start(UUID)
        /// A focus block, through `PomodoroEngine.startFocus`; offered only with no focus under way.
        case startFocus
        /// A focus paused (a meeting joined): carried on, never started over.
        case resumeFocus
        /// Opens where the line lives, named: "Today ›" in the notch, "Open ↗" in the window.
        case go(String)

        var title: String {
            switch self {
            case .join: "Join"
            case .openInCalendar: "Open"
            case .start, .startFocus: "Start"
            case .resumeFocus: "Resume"
            case .go(let label): label
            }
        }
    }

    /// The mark the row draws: its own, else its icon.
    var rowMark: NotchTimeMark {
        guard mark == .none else { return mark }
        switch icon {
        case .symbol(let name): return .symbol(name, hex: colorHex)
        case .asset(let name): return .asset(name, hex: colorHex)
        }
    }
}

/// Home's Up next: the three most pressing things outside the sessions, each
/// led by its time and ending in its one action (NotchHome; Rox's and Tana's
/// rows): Join, Approve and Start happen here, ↗ opens the window.
enum UpNext {
    /// Something an integration has to say, such as today's revenue.
    struct News: Equatable {
        let integration: Integration
        let text: String
        let detail: String
    }

    struct Inputs {
        var events: [CalendarEventItem] = []
        var github: GitHubSnapshot? = nil
        var fiveHour: RateLimitWindow? = nil
        /// The time left while a focus session runs, as the timer shows it.
        var focusRemaining: String? = nil
        /// The time left in a focus paused (`focusInProgress`, not running):
        /// Resume is offered, and no new focus over it.
        var focusPaused: String? = nil
        var focusTodayMinutes: Double = 0
        var news: [News] = []
        /// The week's writing, once a week when the coach has something to say.
        var writingRecap: PatternTally.WeekSummary? = nil
        /// A desk to put back, offered by `DeskService` while it stands.
        var deskOffer: DeskOffer? = nil
        /// The board's block under way, and the next timebox today.
        var planNow: PlanNow? = nil
        var nextTimebox: (title: String, at: Date, minutes: Int?)? = nil
        /// Today's open tasks and their estimated minutes.
        var leftToday: (count: Int, minutes: Int)? = nil
        /// What needs you in the board's Inbox (`Inbox.needsYou`): how many,
        /// the oldest's title and its tab.
        var inbox: (count: Int, title: String, detail: String)? = nil
        /// The oldest board item that needs you, and its ticket's priority:
        /// it dates the line.
        var inboxItem: Inbox.Item? = nil
        var inboxPriority: BoardPriority = .none
        /// The machine's oldest, when nothing of this Mac's is before it.
        var inboxMachine: InboxMachine.Next? = nil
        /// The most pressing approved ticket Start can run on this Mac,
        /// offered when nothing runs (`HomeNow.readyTicket`).
        var readyTicket: (id: UUID, ticket: String, priority: BoardPriority)? = nil
        /// What its last Start in the notch came to, when it did not launch.
        var readyNote: HomeNow.StartOutcome? = nil
        /// Offer a focus block: nothing runs and no focus does.
        var offersFocus = false
        var focusMinutes = 25
        var focusSessionsToday = 0
        var focusGoal = 4
        /// One session's hero: the plan's limit line stays in the three.
        var pinLimit = false
        var now = Date()
        var calendar = Calendar.current
    }

    /// How pressing a kind of line is; the three highest are shown.
    enum Urgency {
        case meetingSoon, limitReached, focusRunning, waitingTicket, failingChecks, timeboxNow, meetingWithinHour, timeboxSoon, reviews
        case readyToMerge, deskOffer, readyToStart, limitHalf, meetingLater, leftToday, focusToday, integrationNews, writingRecap, limitLow
    }

    static func score(_ u: Urgency) -> Int {
        switch u {
        case .meetingSoon: 95
        case .limitReached: 90
        case .focusRunning: 88
        case .waitingTicket: 85
        case .failingChecks: 80
        case .timeboxNow: 75
        case .meetingWithinHour: 70
        case .timeboxSoon: 65
        case .reviews: 60
        case .readyToMerge: 55
        case .deskOffer: 50
        case .readyToStart: 45
        case .limitHalf: 40
        case .meetingLater: 30
        case .leftToday: 25
        case .focusToday: 20
        case .integrationNews: 15
        case .writingRecap: 12
        case .limitLow: 10
        }
    }

    static let shown = 3

    static func lines(_ i: Inputs) -> [UpNextLine] {
        var ranked: [(Int, UpNextLine)] = []
        func add(_ u: Urgency, _ line: UpNextLine) { ranked.append((score(u), line)) }

        // Today's next timed event: its time first, Join at its end.
        if let e = CalendarService.comingUp(i.events, now: i.now)
            .first(where: { i.calendar.isDate($0.startDate, inSameDayAs: i.now) }) {
            let lead = e.startDate.timeIntervalSince(i.now)
            let length = Inbox.span(e.endDate.timeIntervalSince(e.startDate))
            let (u, detail): (Urgency, String) =
                lead <= 0 ? (.meetingSoon, "now")
                : lead <= 600 ? (.meetingSoon, TodayAgenda.inMinutes(lead))
                : lead <= 3600 ? (.meetingWithinHour, TodayAgenda.inMinutes(lead))
                : (.meetingLater, length)
            add(u, UpNextLine(kind: .event, icon: .symbol("calendar"), colorHex: e.colorHex, text: e.title,
                              detail: detail, destination: .tab(.today), lead: TodayAgenda.clock(e.startDate),
                              mark: .event(hex: e.colorHex), action: e.joinURL != nil ? .join(e) : .openInCalendar(e)))
        }

        if let gh = i.github {
            let failing = gh.failing
            if let first = failing.first {
                let text = failing.count == 1 ? "Checks failing on #\(first.number)" : "Checks failing on \(failing.count) pull requests"
                let repo = first.repository.split(separator: "/").last.map(String.init) ?? first.repository
                add(.failingChecks, UpNextLine(kind: .failingChecks, icon: .symbol("arrow.triangle.pull"), colorHex: BotState.error.hex,
                                               text: text, detail: failing.count == 1 ? repo : "GitHub", destination: .tab(.inbox),
                                               lead: "today", mark: .dot(hex: BotState.error.hex), action: .go("Inbox ›")))
            }
            // Yours, ready to merge: Merge is the window's, after its confirmation.
            if let ready = gh.readyToMerge.first {
                add(.readyToMerge, UpNextLine(kind: .readyToMerge, icon: .symbol("arrow.triangle.merge"), colorHex: BotState.finished.hex,
                                              text: "PR #\(ready.number)", detail: "ready to merge", destination: .gitReady(ready.url),
                                              lead: "today", mark: .dot(hex: BotState.finished.hex), action: .go("Open ↗")))
            }
            // Git's Review requested group, oldest first: never your own PR.
            let asked = GitInbox.reviewRequested(gh)
            if let oldest = asked.first {
                // The Git study's line: "Review requested · 2", the oldest named; Open goes to Git.
                let n = asked.count
                add(.reviews, UpNextLine(kind: .reviews, icon: .symbol("eye"), colorHex: BotState.approval.hex,
                                         text: "Review requested · \(n)", detail: reviewDetail(oldest, of: n, now: i.now),
                                         destination: .git(oldest.pr.url), lead: GitInbox.age(GitInbox.waitingSince(oldest), now: i.now),
                                         mark: .dot(hex: BotState.approval.hex), action: .go("Open ↗")))
            }
        }

        // The plan's limit: "5 h ▬ Claude 62% resets 16:40".
        if let w = i.fiveHour {
            let p = w.percentUsed
            let reset = w.resetsAt.map { "resets " + $0.formatted(date: .omitted, time: .shortened) }
            if p >= 100 {
                add(.limitReached, UpNextLine(kind: .limit, icon: .symbol("gauge.with.dots.needle.67percent"), colorHex: BotState.ratelimit.hex,
                                              text: "Claude 100%", detail: reset ?? "used up", destination: .tab(.sessions),
                                              lead: "5 h", mark: .meter(percent: 100)))
            } else {
                add(p >= 50 ? .limitHalf : .limitLow,
                    UpNextLine(kind: .limit, icon: .symbol("gauge.with.dots.needle.33percent"), colorHex: nil, text: "Claude \(p)%",
                               detail: reset ?? "5-hour limit", meter: p, destination: .tab(.sessions), lead: "5 h", mark: .meter(percent: p)))
            }
        }

        if let left = i.focusRemaining {
            add(.focusRunning, UpNextLine(kind: .focus, icon: .symbol("timer"), colorHex: BotState.error.hex, text: "Focus",
                                          detail: "\(left) left", destination: .tab(.focus), lead: "focus",
                                          mark: .dot(hex: NotchInk.focus), action: .go("Focus ›")))
        } else if let left = i.focusPaused {
            add(.focusRunning, UpNextLine(kind: .focus, icon: .symbol("pause"), colorHex: BotState.error.hex, text: "Focus paused",
                                          detail: "\(left) left", destination: .tab(.focus), lead: "focus",
                                          mark: .dot(hex: NotchInk.focus), action: .resumeFocus))
        } else if i.offersFocus || i.focusTodayMinutes >= 1 {
            // A focus block to start: the timer's length, and how many today.
            let today = i.focusGoal > 0 ? "\(i.focusSessionsToday) of \(i.focusGoal) today" : duration(minutes: i.focusTodayMinutes) + " today"
            add(.focusToday, UpNextLine(kind: .focus, icon: .symbol("timer"), colorHex: nil, text: "\(i.focusMinutes) m focus",
                                        detail: today, destination: .tab(.focus), lead: "focus",
                                        mark: .dot(hex: NotchInk.focus), action: .startFocus))
        }
        if let r = i.readyTicket {
            // A Start that did not launch says why here; queued, it starts by itself.
            let (detail, action): (String, UpNextLine.Action?) = switch i.readyNote {
            case .refused(let why)?: ("Didn't start: " + why, .start(r.id))
            case .queued?: ("waits for a free slot", nil)
            default: ("approved, ready to start", .start(r.id))
            }
            add(.readyToStart, UpNextLine(kind: .readyTicket, icon: .symbol("play"), colorHex: nil, text: r.ticket,
                                          detail: detail, destination: .board(r.id),
                                          lead: "ready", mark: .priority(r.priority), action: action))
        }

        for n in i.news {
            add(.integrationNews, UpNextLine(kind: .integration(n.integration), icon: .asset(n.integration.glyphAsset), colorHex: nil,
                                             text: n.text, detail: n.detail, destination: .integration(n.integration), lead: "today"))
        }

        if let week = i.writingRecap, let top = week.top.first {
            add(.writingRecap, UpNextLine(kind: .writingRecap, icon: .symbol("pencil.and.scribble"), colorHex: nil,
                                          text: "Your writing week", detail: "\(week.fixesTaken) fixes · \(top.rule)",
                                          destination: .coach, lead: "week"))
        }

        if let w = i.inbox, w.count > 0 {
            let waited = (i.inboxItem?.since ?? i.inboxMachine?.since).map { Inbox.span(i.now.timeIntervalSince($0)) } ?? "now"
            if let m = i.inboxMachine, let ticket = m.ticket {
                // The machine's gate is answered in its ticket: the line opens it.
                add(.waitingTicket, UpNextLine(kind: .waitingTicket, icon: .symbol("tray.full"), colorHex: BotState.approval.hex,
                                               text: m.name, detail: m.why + (w.count > 1 ? " · \(w.count) in Inbox" : ""),
                                               destination: .board(ticket), lead: waited, mark: .priority(i.inboxPriority), action: .go("Open ↗")))
            } else {
                add(.waitingTicket, UpNextLine(kind: .waitingTicket, icon: .symbol("tray.full"), colorHex: BotState.approval.hex,
                                               text: w.count == 1 ? w.title : "\(w.count) need you",
                                               detail: w.count == 1 ? "Inbox · \(w.detail)" : "Inbox", destination: .inbox,
                                               lead: waited, mark: .dot(hex: BotState.approval.hex), action: .go("Open ↗")))
            }
        }
        if let p = i.planNow, i.focusRemaining == nil {
            add(.timeboxNow, UpNextLine(kind: .plan, icon: .symbol("calendar.day.timeline.left"), colorHex: nil, text: p.title,
                                        detail: "until " + p.end.formatted(date: .omitted, time: .shortened), destination: .plan,
                                        lead: "now", mark: .now, action: .go("Today ›")))
        }
        if let n = i.nextTimebox, n.at > i.now, n.at.timeIntervalSince(i.now) <= 3600 {
            add(.timeboxSoon, UpNextLine(kind: .plan, icon: .symbol("calendar.day.timeline.left"), colorHex: nil, text: n.title,
                                         detail: n.minutes.map { "timebox · " + Inbox.span(Double($0) * 60) } ?? "timebox",
                                         destination: .plan, lead: TodayAgenda.clock(n.at), mark: .task, action: .go("Today ›")))
        }
        if let l = i.leftToday, l.count > 0 {
            add(.leftToday, UpNextLine(kind: .plan, icon: .symbol("sun.max"), colorHex: nil, text: "\(l.count) left today",
                                       detail: l.minutes > 0 ? duration(minutes: Double(l.minutes)) : "", destination: .plan,
                                       lead: "today", mark: .task, action: .go("Today ›")))
        }

        switch i.deskOffer {
        case .connected(let desk, let name, let display)?:
            add(.deskOffer, UpNextLine(kind: .desk, icon: .symbol("macwindow.on.rectangle"), colorHex: nil,
                                       text: "\(display) connected", detail: putBack(name), destination: .desk(desk),
                                       lead: "now", action: .go("Put back")))
        case .restoreBeforeFocus?:
            add(.deskOffer, UpNextLine(kind: .desk, icon: .symbol("macwindow.on.rectangle"), colorHex: nil,
                                       // The question first, its words split so both lines fit the card.
                                       text: "Put your windows back?", detail: "As they were before focus",
                                       destination: .restoreBeforeFocus, lead: "now", action: .go("Put back")))
        case nil:
            break
        }

        // Stable: equal scores keep the order they were added in.
        var top = ranked.enumerated()
            .sorted { $0.element.0 != $1.element.0 ? $0.element.0 > $1.element.0 : $0.offset < $1.offset }
            .map(\.element.1)
        if i.pinLimit, let limit = top.firstIndex(where: { $0.kind == .limit }), limit >= shown {
            top[shown - 1] = top[limit]
        }
        return Array(top.prefix(shown))
    }

    /// "pandacode #212, oldest, 3 d": the review waiting longest.
    static func reviewDetail(_ p: GitPull, of count: Int, now: Date) -> String {
        "\(p.repoName) #\(p.pr.number)" + (count > 1 ? ", oldest" : "") + ", " + GitInbox.age(GitInbox.waitingSince(p), now: now)
    }

    /// "Put your Coding desk back?" — or "Put Desk 2 back?" for a desk its
    /// name already calls one.
    static func putBack(_ desk: String) -> String {
        let words = desk.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        return words.contains("desk") ? "Put \(desk) back?" : "Put your \(desk) desk back?"
    }

    /// "45m", "1h 25m", "2h".
    static func duration(minutes: Double) -> String {
        let m = Int(minutes.rounded()), h = m / 60, r = m % 60
        if h == 0 { return "\(m)m" }
        return r == 0 ? "\(h)h" : "\(h)h \(r)m"
    }
}
