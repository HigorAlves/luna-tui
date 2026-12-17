import Foundation
import LunaCore
import LunaMachine
import BuddyEngine
import LunaDesign
import LunaMachine

// `Inbox`'s decisions fed with what Luna knows now: the runs, `HookServer`'s held requests, the queue, the GitHub poll.

extension Inbox {
    /// What Luna knows now: the runs' states and sessions, `HookServer`'s held
    /// requests (each matched to its ticket by its run's session), the queue,
    /// the GitHub poll's pull requests.
    @MainActor
    static func facts(board: Board, runs: RunController = .shared, held: HookServer.HeldRequests? = nil, hooks: HookServer = .shared) -> Facts {
        let held = held ?? hooks.held
        var f = Facts()
        for t in board.tasks where !t.isDone && !t.runs.isEmpty {
            if let s = runs.state(of: t) { f.states[t.id] = s }
            let live = runs.liveSession(for: t)
            if let live { f.sessions[t.id] = live.id }
            guard let sid = live?.agentSessionId ?? t.runs.last?.agentSessionId else { continue }
            if let a = held.approvals.first(where: { $0.sessionId == sid }) { f.approvals[t.id] = a }
            if let q = held.questions.first(where: { $0.sessionId == sid }) { f.questions[t.id] = q }
        }
        return f
    }

    /// The notch's Up next, by the one rule (`needsYouCount`): how many need
    /// you, the oldest of the board's (else the more pressing of Slack's and
    /// Teams' asks, Slack's on a tie), and the tab the Inbox opens on for it:
    /// that item's own (its split, or the chat's tool), never an empty one.
    nonisolated static func upNext(items: [Item], board: Board, slack: SlackItems.Sections?,
                                   teams: TeamsItems.Sections?) -> (count: Int, title: String, detail: String, tab: String)? {
        let asks = slack.map(InboxSlack.needingYou) ?? []
        let teamsAsks = teams.map(InboxTeams.needingYou) ?? []
        let count = needsYouCount(board: items.count, slack: slack, teams: teams)
        if let first = items.first {
            let title = board.tasks.first { $0.id == first.taskId }?.title ?? first.ticket
            return (count, title, first.split.label, first.split.rawValue)
        }
        switch chatFirst(slack: asks.first?.priority, slackAsks: !asks.isEmpty, teams: teamsAsks.first?.priority, teamsAsks: !teamsAsks.isEmpty) {
        case InboxSlack.tabId?:
            return asks.first.map { (count, SlackItems.line($0, summaryMax: 60), "Slack", InboxSlack.tabId) }
        case InboxTeams.tabId?:
            return teamsAsks.first.map { (count, TeamsItems.line($0, summaryMax: 60), "Teams", InboxTeams.tabId) }
        default:
            return nil
        }
    }

    /// Up next's line, from the cache the band's badge reads (`InboxNeeds`).
    @MainActor
    static func needsYou(_ needs: InboxNeeds = .shared) -> (count: Int, title: String, detail: String)? {
        needs.upNext.map { ($0.count, $0.title, $0.detail) }
    }

    /// The same, worked out now from the engines given.
    @MainActor
    static func needsYou(board: Board, slack: SlackInbox, teams: TeamsInbox = .shared) -> (count: Int, title: String, detail: String)? {
        live(board: board, slack: slack, teams: teams).map { ($0.count, $0.title, $0.detail) }
    }

    /// The tab Up next opens the Inbox on: the oldest item's (`upNext`), All when nothing needs you.
    @MainActor
    static func upNextTab(_ needs: InboxNeeds = .shared) -> String { needs.upNext?.tab ?? allTab }

    @MainActor
    static func upNextTab(board: Board, slack: SlackInbox, teams: TeamsInbox = .shared) -> String {
        live(board: board, slack: slack, teams: teams)?.tab ?? allTab
    }

    @MainActor
    private static func live(board: Board, slack: SlackInbox, teams: TeamsInbox) -> (count: Int, title: String, detail: String, tab: String)? {
        upNext(items: asks(board: board, facts: facts(board: board)), board: board,
               slack: slack.isSetUp ? slack.sections : nil, teams: teams.isSetUp ? teams.sections : nil)
    }

    /// Whose ask comes first when the board has none: the one that asks, the
    /// more pressing when both do, Slack's on a tie.
    nonisolated static func chatFirst(slack: ChatPriority?, slackAsks: Bool, teams: ChatPriority?, teamsAsks: Bool) -> String? {
        switch (slackAsks, teamsAsks) {
        case (false, false): return nil
        case (true, false): return InboxSlack.tabId
        case (false, true): return InboxTeams.tabId
        case (true, true): return (teams?.rank ?? 9) < (slack?.rank ?? 9) ? InboxTeams.tabId : InboxSlack.tabId
        }
    }

}
