import Foundation
import LunaMachine

/// Where the session tools read: the stores the machine keeps, and what of it
/// is read on asking. Reads only: there is no way from here to a write of the
/// machine's (`SessionToolsScanTests`), and no token reaches a tool's answer.
/// A source that isn't the machine's yet says so (`Away`).
@MainActor
struct SessionSources {
    /// Why a source can't be read, in a sentence for the agent.
    struct Away: LocalizedError, Equatable {
        let why: String
        init(_ why: String) { self.why = why }
        var errorDescription: String? { why }
    }

    /// The board as it is shown: the machine's, or it says why not.
    var board: () -> Board = { Board() }
    var tickets: () -> (any MachineTicketsSource)? = { nil }
    var detail: (String) async throws -> TicketDetail = { _ in throw Away(SessionSources.noTickets) }
    var diff: (String, String?) async throws -> TicketDiff = { _, _ in throw Away(SessionSources.noTickets) }
    var pulls: () throws -> [MachinePullRequest] = { throw Away(SessionSources.noGitHub) }
    var pull: (String, Int) async throws -> PrDetail = { _, _ in throw Away(SessionSources.noGitHub) }
    var patch: (String, Int, String) async throws -> GitHubFilePatch = { _, _, _ in throw Away(SessionSources.noGitHub) }
    var inbox: () -> [InboxQueue.Entry] = { [] }
    /// The areas the machine serves here: what of the Inbox may be read.
    struct Served: Equatable { var tickets = false, github = false, slack = false }
    var served: () -> Served = { Served() }
    var jiraSearch: (String, String?) async throws -> [JiraIssue] = { _, _ in throw Away(SessionSources.noJira) }
    var jiraIssue: (JiraRef) async throws -> JiraIssue = { _ in throw Away(SessionSources.noJira) }
    var slack: () throws -> [SlackItem] = { throw Away(SessionSources.noSlack) }
    /// Each workspace's name, by its team id.
    var slackWorkspaces: () -> [String: String] = { [:] }
    var slackThread: (String) async throws -> MachineSlackThread = { _ in throw Away(SessionSources.noSlack) }
    var backlog: () async throws -> [BacklogItem] = { throw Away(SessionSources.noBacklog) }

    nonisolated static let noTickets = "No Harness is connected, so the tickets aren't read: the user sets one up in Settings → Integrations → Harness."
    nonisolated static let noSlack = "The Harness doesn't read Slack here: the user connects a Harness and turns that on in Settings → Chat → Slack."
    nonisolated static let noJira = "The Harness doesn't read Jira here: the user adds a site in Settings → Integrations → Jira."
    nonisolated static let noGitHub = "No Harness is connected, so GitHub isn't read: the user sets one up in Settings → Integrations → Harness."
    nonisolated static let noBacklog = "The Harness's backlog isn't read here: no Harness is connected: the user sets one up in Settings → Integrations → Harness."

    #if !APPSTORE
    static var live: SessionSources {
        var s = SessionSources()
        s.board = { BoardStore.shared.board }
        s.tickets = { BoardStore.shared.tickets }
        s.detail = { id in try await machine { try await $0.detail(ticket: id) } }
        s.diff = { id, file in try await machine { try await $0.diff(ticket: id, file: file) } }
        s.pulls = {
            guard MachineConnection.shared.isSetUp else { throw Away(noGitHub) }
            let github = MachineConnection.shared.github
            var seen = Set<String>()
            return ((github.inbox?.prs ?? []) + (github.all?.prs ?? [])).filter { seen.insert($0.id).inserted }
        }
        s.pull = { repo, number in
            guard MachineConnection.shared.isSetUp else { throw Away(noGitHub) }
            return try await MachinePulls.shared.client().detail(repo: repo, number: number)
        }
        s.patch = { repo, number, path in
            guard MachineConnection.shared.isSetUp else { throw Away(noGitHub) }
            return try await MachinePulls.shared.client().patch(repo: repo, number: number, path: path)
        }
        s.served = { Served(tickets: BoardStore.shared.tickets != nil, github: MachineConnection.shared.isSetUp, slack: SlackInbox.shared.isSetUp) }
        s.inbox = { InboxDeck.shared.entries() }
        s.jiraSearch = { try await jira().search($0, site: $1) }
        s.jiraIssue = { try await jira().issue($0) }
        s.slack = {
            guard SlackInbox.shared.isSetUp else { throw Away(noSlack) }
            return SlackInbox.shared.items.values.filter { $0.doneAt == nil }.sorted { $0.arrivedAt > $1.arrivedAt }
        }
        s.slackWorkspaces = { Dictionary(SlackInbox.shared.machineWorkspaces.compactMap { w in w.team.flatMap { t in w.name.map { (t, $0) } } }, uniquingKeysWith: { a, _ in a }) }
        s.slackThread = {
            guard SlackInbox.shared.isSetUp else { throw Away(noSlack) }
            return try await MachineConnection.shared.domains.slack.thread($0)
        }
        s.backlog = {
            let ops = MachineConnection.shared.domains.ops
            guard ops.status != .off else { throw Away(noBacklog) }
            if let held = ops.backlog.value { return held }
            guard let read = try await ops.ask({ try await $0.backlog() }) else { throw Away(noBacklog) }
            return read
        }
        return s
    }

    private static func machine<T: Sendable>(_ read: (MachineClient) async throws -> T) async throws -> T {
        guard let source = BoardStore.shared.tickets else { throw Away(noTickets) }
        if let why = source.refusal { throw Away(why) }
        guard let answer = try await source.ask(read) else { throw Away("Luna stopped reading the Harness meanwhile.") }
        return answer
    }

    private static func jira() throws -> any JiraMachine {
        guard JiraStore.shared.canRead, let machine = JiraStore.shared.machine else { throw Away(noJira) }
        if let why = machine.offline { throw Away(why) }
        return machine
    }
    #else
    static var live: SessionSources { SessionSources() }
    #endif
}
