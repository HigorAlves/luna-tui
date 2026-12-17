import Foundation
import BuddyEngine

/// What the closed island's right ear shows: one thing at a time, the first
/// rung that applies (docs/design/island/island-redesign.html, "Closed"). The
/// buddy on the left already shows *how* things are; this says *what*: one
/// glyph and one number, coloured by meaning.
///
/// The order: what needs you (summed), what's running, what's next — then
/// what is left over (done, near the limit, parked, at rest). A stopped
/// session (an error, the plan's limit) sits between needs you and running:
/// the agent cannot go on until something changes. Focus is not a rung: its
/// timer has a bubble of its own beside the island (`FocusBubble`).
enum CompactRung: Equatable {
    /// Something needs you: approvals, questions, plans to approve, PRs to
    /// review, P0 messages, summed (`NeedsYou`). Lit by a P0 message, a red
    /// check or a clock gone over, never during focus.
    case needsYou(count: Int, lit: Bool)
    /// A session stopped on an error.
    case error
    /// The plan limit is reached; work resumes when it resets.
    case limited(resetsAt: Date?)
    /// Agents at work: the longest turn's start, how many, and for one
    /// session whose harness reports it, its phase.
    case working(since: Date?, count: Int, phase: Phase?)
    /// An event starts within ten minutes, or is on now (0).
    case meeting(minutes: Int, colorHex: String?)
    /// A timeboxed task's block is under way: the minutes left, and how far through it is.
    case timebox(title: String, minutesLeft: Int, progress: Double)
    /// A session finished while the island was closed.
    case done
    /// The 5-hour window is 80 % used.
    case nearLimit(percent: Int)
    /// Windows are parked in the notch: how many.
    case parked(count: Int)
    /// Nothing else applies.
    case rest(RestShown)

    enum RestShown: Equatable { case nothing, nextEvent(Date), planUsage(Int) }

    /// A run's phase, as its harness says it: "3 of 5".
    struct Phase: Equatable, Sendable {
        let index: Int
        let total: Int
    }

    struct Inputs {
        var sessions: [AgentTask] = []
        /// What needs you, summed (`IslandState.needsYou`).
        var needsYou = NeedsYou()
        var focusRunning = false
        /// Quiet focus runs: what needs you waits in the bubble's count ("3 held"), not on the rung.
        var quietFocus = false
        /// Lines Settings → Focus let through this focus (a P0, a VIP's: `SlackSay`,
        /// `TeamsSay`), still open: they light the rung, even in quiet focus,
        /// counted alone — never the held requests' count with them.
        var letThrough = 0
        var events: [CalendarEventItem] = []
        var unseenFinished = false
        var fiveHour: RateLimitWindow? = nil
        /// The window that is used up, when one is: its reset is the one to show.
        var usedUp: RateLimitWindow? = nil
        var rest: IslandRestItem = .nothing
        /// Windows parked in the notch (`ParkedShelf`).
        var parked = 0
        /// The board's block under way (`PlanClock`).
        var timebox: PlanNow? = nil
        /// Each Luna-run session's phase, by task id (`AgentTask.id`).
        var phases: [String: Phase] = [:]
        var now = Date()
    }

    static let meetingLead: TimeInterval = 10 * 60

    /// The focus a line said now comes through: the one running, nil outside a focus.
    nonisolated static func focusSaidIn(running: Bool, isFocus: Bool, focusID: Int?) -> Int? {
        running && isFocus ? focusID : nil
    }

    /// A line let through still counts while the focus it came through runs
    /// and its item is open: done, or the focus over, it goes out.
    nonisolated static func stillLetThrough(saidInFocus: Int?, focusID: Int?, open: Bool) -> Bool {
        saidInFocus != nil && saidInFocus == focusID && open
    }
    static let nearLimitPercent = 80

    static func pick(_ i: Inputs) -> CompactRung {
        // 1 · Needs you.
        let needs = i.needsYou
        if needs.count > 0, !i.quietFocus {
            return .needsYou(count: needs.count, lit: needs.lit(focusing: i.focusRunning) || i.letThrough > 0)
        }
        // Quiet focus: only what it let through, lit.
        if i.quietFocus, i.letThrough > 0 { return .needsYou(count: i.letThrough, lit: true) }

        // A session stopped: it waits on something changing.
        if i.sessions.contains(where: { $0.state == .error }) { return .error }
        if i.sessions.contains(where: { $0.state == .ratelimit }) {
            return .limited(resetsAt: (i.usedUp ?? i.fiveHour)?.resetsAt)
        }

        // 2 · Running.
        let working = i.sessions.filter { [.working, .thinking, .searching].contains($0.state) }
        if !working.isEmpty {
            let phase = working.count == 1 ? i.phases[working[0].id] : nil
            return .working(since: working.compactMap(\.turnStartedAt).min(), count: working.count, phase: phase)
        }

        // 3 · Next: a meeting inside ten minutes wins over a timebox.
        let next = CalendarService.comingUp(i.events, now: i.now).first
        if let next, next.startDate.timeIntervalSince(i.now) <= meetingLead {
            let minutes = Int((max(0, next.startDate.timeIntervalSince(i.now)) / 60).rounded(.up))
            return .meeting(minutes: minutes, colorHex: next.colorHex)
        }
        if let t = i.timebox, t.start <= i.now, i.now < t.end {
            let total = t.end.timeIntervalSince(t.start)
            let left = Int((t.end.timeIntervalSince(i.now) / 60).rounded(.up))
            let progress = total > 0 ? min(1, max(0, i.now.timeIntervalSince(t.start) / total)) : 0
            return .timebox(title: t.title, minutesLeft: left, progress: progress)
        }

        if i.unseenFinished { return .done }

        if let p = i.fiveHour?.percentUsed, p >= nearLimitPercent { return .nearLimit(percent: p) }

        if i.parked > 0 { return .parked(count: i.parked) }

        switch i.rest {
        case .nothing:
            return .rest(.nothing)
        case .nextEvent:
            guard let next, Calendar.current.isDate(next.startDate, inSameDayAs: i.now) else { return .rest(.nothing) }
            return .rest(.nextEvent(next.startDate))
        case .planUsage:
            return i.fiveHour.map { .rest(.planUsage($0.percentUsed)) } ?? .rest(.nothing)
        }
    }
}

extension CompactRung {
    /// What a click on this rung opens, when it is not Home: the Inbox for
    /// what needs you, Today for a meeting or a timebox, the shelf for the
    /// parked windows.
    var opens: IslandView? {
        switch self {
        case .needsYou: .inbox
        case .meeting, .timebox: .plan
        case .parked: .parked
        default: nil
        }
    }
}

/// What the closed island rests on when nothing else applies
/// (Settings → Island). Nothing by default: a closed island stays closed.
enum IslandRestItem: String, CaseIterable {
    case nothing, nextEvent, planUsage

    var label: String {
        switch self {
        case .nothing: "Nothing"
        case .nextEvent: "Next event"
        case .planUsage: "Plan usage"
        }
    }
}
