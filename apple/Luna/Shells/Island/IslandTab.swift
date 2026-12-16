import Foundation
import BuddyEngine
import LunaDesign

/// The island's six tabs, in the order the header shows them, left of the
/// camera. What needs you, Drop and Settings sit apart on its right: they are
/// actions, not places (docs/design/island/island-redesign.html, "Header").
/// Calendar folded into Today, GitHub into Inbox (the pull requests that need
/// you) and Home.
enum IslandTab: String, CaseIterable {
    case home, inbox, today, sessions, focus, chat

    var label: String {
        switch self {
        case .home: "Home"
        case .inbox: "Inbox"
        case .today: "Today"
        case .sessions: "Sessions"
        case .focus: "Focus"
        case .chat: "Chat"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house.fill"
        case .inbox: "tray.fill"
        case .today: "clock.fill"
        case .sessions: "sparkles"
        case .focus: "timer"
        case .chat: "bubble.left.fill"
        }
    }

    /// The view the tab opens.
    var view: IslandView {
        switch self {
        case .home: .overview
        case .inbox: .inbox
        case .today: .plan
        case .sessions: .claude
        case .focus: .pomodoro
        case .chat: .prompt
        }
    }

    /// The tab a view belongs to, lit while it shows. The moments open on
    /// their own and belong to none.
    static func of(_ view: IslandView) -> IslandTab? {
        switch view {
        case .overview, .empty, .integration: .home
        case .inbox, .inboxZero: .inbox
        case .plan: .today
        case .claude, .session, .sessionDone: .sessions
        case .pomodoro: .focus
        case .prompt, .conversation: .chat
        default: nil
        }
    }

    /// A dot on a tab that is not chosen: something there wants you, in the
    /// colour of what it is.
    enum Dot: Equatable {
        /// Something waits on your answer: amber.
        case waiting
        /// A session is at work: the working blue.
        case working
        /// A meeting starts within ten minutes: the calendar's blue.
        case meeting
        /// News held for you, the buddy's GitHub line not yet seen: white.
        case news

        /// Its colour.
        var hex: String {
            switch self {
            case .waiting: BotState.approval.hex
            case .working: BotState.working.hex
            case .meeting: Self.calendarHex
            case .news: "#F3F7FC"
            }
        }

        /// Blue means calendar, on the island as in the window's Today.
        static let calendarHex = NotchInk.calendar
    }

    /// What the header's dots read, worked out once a draw.
    struct DotInputs: Equatable {
        /// Something in the Inbox needs you (`NeedsYou.count`).
        var needsYou = 0
        /// A session waits on an approval or a question.
        var sessionWaits = false
        /// A session is working.
        var sessionWorks = false
        /// Minutes to the next event, when there is one.
        var minutesToNextEvent: Double? = nil
        /// The buddy's GitHub line, held and not yet seen (`githubAnnouncement`).
        var githubNews = false
    }

    /// Inside this, a meeting lights Today.
    static let meetingLead: Double = 10

    func dot(_ i: DotInputs) -> Dot? {
        switch self {
        case .inbox: i.needsYou > 0 ? .waiting : i.githubNews ? .news : nil
        case .sessions: i.sessionWaits ? .waiting : i.sessionWorks ? .working : nil
        case .today: i.minutesToNextEvent.map { $0 <= Self.meetingLead ? .meeting : nil } ?? nil
        case .home, .focus, .chat: nil
        }
    }
}
