import Foundation

/// Settings' panes that need the Harness (the Harness group: Projects, Tickets & Planner, Inbox, Budgets; and GitHub,
/// Jira, Slack): no flag, shown while it is connected, and on a first connect, their panes off meanwhile. With none set
/// up, or one that can't be reached (and while trying again after that), only Settings → Harness shows, which says
/// what to do. Pure.
enum MachineGroupState: Equatable, Sendable {
    case hidden
    case live
    /// Set up, connecting for the first time: why its panes are off.
    case away(String, detail: String?)
    /// Set up, but it failed, in its words: its panes are hidden until it is connected again. Not `hidden`: the screens
    /// say the Harness is offline, not "Connect a Harness".
    case unreachable(String)

    var isShown: Bool {
        switch self {
        case .live, .away: true
        case .hidden, .unreachable: false
        }
    }
    /// Why its panes can't be changed now; nil while live.
    var off: String? {
        switch self {
        case .away(let why, _): why
        case .unreachable: "Off: the Harness can't be reached"
        case .hidden, .live: nil
        }
    }
    var detail: String? {
        switch self {
        case .away(_, let detail): detail
        case .unreachable(let why): why
        case .hidden, .live: nil
        }
    }

    /// From the connection: off (nothing set up), live, down in its words, or connecting (`failed`: what the last try
    /// came back with, so trying again after a failure stays unreachable and the sidebar never flickers).
    static func of(isOff: Bool, isLive: Bool, down: String?, failed: String? = nil) -> MachineGroupState {
        if isOff { return .hidden }
        if isLive { return .live }
        if let why = down ?? failed { return .unreachable(why) }
        return .away("Off: Luna is connecting to the Harness", detail: nil)
    }

    /// The App Store build has no connection: set up once a token is kept, unreachable when the last Test failed.
    static func asked(hasToken: Bool, failed: String?) -> MachineGroupState {
        guard hasToken else { return .hidden }
        if let failed { return .unreachable(failed) }
        return .live
    }
}
