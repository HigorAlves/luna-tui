import BuddyEngine
import Foundation

// MARK: - HarnessUnavailable
// The one page a screen of the Harness's (the board, Today, the Inbox, Git,
// Jira, Slack, Harness mode) becomes when the Harness can't be used: when it
// shows and what it says. Pure: the gate view hands in the facts.

enum HarnessUnavailable {
    enum Reason: Equatable, Sendable { case notSetUp, offline, tokenRefused, noToken, badAddress, trying, unread }
    enum Connection: Equatable, Sendable { case off, connecting, live, down }
    enum Problem: Equatable, Sendable {
        case unreachable(String), tokenRefused(String), noToken(String), badAddress(String), other(String)
    }

    struct Facts: Equatable, Sendable {
        var isSetUp: Bool
        var connection: Connection
        var problem: Problem?
        var screenProblem: String?
        var address: String?
    }

    struct Subject: Equatable, Sendable {
        var name: String
        var plural = false
    }

    enum Action: Equatable, Sendable { case tryAgain, trying, connect, openSettings(String) }

    struct Detail: Equatable, Sendable {
        var label: String
        var value: String
    }

    struct Page: Equatable, Sendable {
        var code = ""
        var title = ""
        var line = ""
        var primary = Action.tryAgain
        var secondary: Action?
        var note: String?
        var details: [Detail] = []
        var steps: [String] = []
        var buddy = BotState.idle
        var footer = ""
    }

    /// Whether the screen is the page, and why; nil, the screen shows. The connection's reason wins over the screen's own,
    /// and a first connect with nothing failed yet keeps what was read on screen.
    static func reason(_ facts: Facts) -> Reason? {
        guard facts.isSetUp else { return .notSetUp }
        switch facts.connection {
        case .down:
            switch facts.problem {
            case .tokenRefused?: return .tokenRefused
            case .noToken?: return .noToken
            case .badAddress?: return .badAddress
            case .unreachable?, .other?, nil: return .offline
            }
        case .connecting: return facts.problem == nil ? nil : .trying
        // Asleep, a screen's own read isn't down either; one that is says so, whatever the connection says.
        case .live, .off: return facts.screenProblem == nil ? nil : .unread
        }
    }

    static let footer = "Focus, the calendar and sessions on this Mac work without it."
    static let settings = Action.openSettings("Open Settings → Harness")
    static let steps = [
        "Run the Harness (make up in the Luna repository), on this Mac or a server you own.",
        "In Settings → Harness, keep its address, and a token if it's on another host.",
        "Test. The screen fills in from the Harness.",
    ]

    static func page(_ reason: Reason, subject: Subject, facts: Facts) -> Page {
        // Mid-sentence, only "The …" and a plural common noun lose their capital; Slack, Jira, Today and Harness mode are names.
        let lower = subject.name.hasPrefix("The ") || subject.plural
            ? subject.name.prefix(1).lowercased() + subject.name.dropFirst() : subject.name
        let unavailable = "\(subject.name) \(subject.plural ? "aren't" : "isn't") available right now"
        let said = facts.problem.map(\.words)
        var page = Page(footer: footer)
        switch reason {
        case .notSetUp:
            page.code = "NO HARNESS YET"
            page.title = "Connect a Harness to use \(lower)"
            page.line = "\(subject.name) \(subject.plural ? "are" : "is") the Harness's. Set its address and token, and Luna shows what it keeps."
            page.primary = .connect
            page.steps = steps
            page.buddy = .idle
            return page
        case .offline:
            page.code = "HARNESS OFFLINE"
            page.title = unavailable
            page.line = "Luna can't reach the Harness. Everything here lives there, and comes back the moment it answers."
            page.primary = .tryAgain
            page.secondary = settings
            page.note = "Luna also tries again by itself."
            page.buddy = .sleeping
        case .tokenRefused:
            page.code = "TOKEN REFUSED"
            page.title = "The Harness didn't let Luna in"
            page.line = "It answered, but refused the token Luna sends. Replace it in Settings → Harness."
            page.primary = .openSettings("Replace the token")
            page.secondary = .tryAgain
            page.buddy = .error
        case .noToken:
            page.code = "NO TOKEN"
            page.title = "Luna has no token for the Harness"
            page.line = said ?? "Luna has no token to send the Harness."
            page.primary = settings
            page.secondary = .tryAgain
            page.buddy = .error
        case .badAddress:
            page.code = "ADDRESS CAN'T BE USED"
            page.title = "Luna won't send to this address"
            page.line = said ?? "The Harness's address can't be used, so nothing was sent."
            page.primary = .openSettings("Fix the address")
            page.buddy = .error
        case .trying:
            page.code = "TRYING AGAIN"
            page.title = unavailable
            page.line = "Asking the Harness… \(lower) comes back here as soon as it answers."
            page.primary = .trying
            page.secondary = settings
            page.buddy = .searching
        case .unread:
            page.code = "COULDN'T READ"
            page.title = "Luna couldn't read \(lower)"
            page.line = facts.screenProblem ?? "The Harness answered, but this screen couldn't be read."
            page.primary = .tryAgain
            page.secondary = settings
            page.buddy = .error
        }
        if let address = facts.address { page.details.append(Detail(label: "Address", value: address)) }
        if let what = reason == .unread ? facts.screenProblem : said { page.details.append(Detail(label: "What came back", value: what)) }
        return page
    }
}

extension HarnessUnavailable.Problem {
    /// The Harness's own sentence, as Luna heard it.
    var words: String {
        switch self {
        case .unreachable(let s), .tokenRefused(let s), .noToken(let s), .badAddress(let s), .other(let s): s
        }
    }
}
