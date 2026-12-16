import Foundation
import LunaMachine

/// The writes a proposal can come to, and no other. Called by
/// `ProposalDesk.accept` alone, which only the user's click on the card calls
/// (`SessionToolsScanTests`). None decides a gate, merges, closes, archives,
/// deletes or aborts. A retry is the same request: tickets, Jira, GitHub
/// and Slack by the key their card was given (Slack's is the Inbox's own, with
/// its rule for a reply that may be there), a hand-off, a take and a report
/// by the session's own id, which the machine decides them by. Nothing is
/// queued while the machine is away.
@MainActor
struct ProposalPort {
    var tickets: ([ProposalContent.Ticket]) async throws -> TicketBatchAnswer = { _ in throw SessionSources.Away(SessionSources.noTickets) }
    var handOff: (ProposalContent.HandOff, _ session: UUID) async throws -> Void = { _, _ in throw SessionSources.Away(SessionSources.noTickets) }
    /// A pull request of a bound session's, told to the machine.
    var pull: (_ ticket: String, _ session: UUID, _ repo: String, _ number: Int, _ branch: String) throws -> Void = { _, _, _, _, _ in throw SessionSources.Away(SessionSources.noTickets) }
    var bind: (_ ticket: String, _ session: UUID) async throws -> Void = { _, _ in throw SessionSources.Away(SessionSources.noTickets) }
    var jiraComment: (JiraRef, _ body: String, _ key: String) async throws -> Void = { _, _, _ in throw SessionSources.Away(SessionSources.noJira) }
    /// The issue's name.
    var jiraIssue: (MachineJiraNewIssue, _ key: String) async throws -> String = { _, _ in throw SessionSources.Away(SessionSources.noJira) }
    var slackReply: (_ item: String, _ text: String, _ key: String) async throws -> Void = { _, _, _ in throw SessionSources.Away(SessionSources.noSlack) }
    var githubComment: (_ repo: String, _ number: Int, _ body: String, _ key: String) async throws -> Void = { _, _, _, _ in throw SessionSources.Away(SessionSources.noGitHub) }
    var githubReply: (_ repo: String, _ number: Int, _ thread: String, _ body: String, _ key: String) async throws -> Void = { _, _, _, _, _ in throw SessionSources.Away(SessionSources.noGitHub) }
    /// The pull request's link.
    var githubPull: (GitHubOpenPR, _ key: String) async throws -> String = { _, _ in throw SessionSources.Away(SessionSources.noGitHub) }

    #if !APPSTORE
    static var live: ProposalPort {
        var port = ProposalPort()
        port.tickets = { rows in
            guard let source = BoardStore.shared.tickets else { throw SessionSources.Away(SessionSources.noTickets) }
            if let why = source.refusal { throw SessionSources.Away(why) }
            let batch = ProposalContent.batch(rows)
            guard let answer = try await source.ask({ try await $0.create(batch) }) else { throw SessionSources.Away("Luna stopped reading the Harness meanwhile.") }
            return answer
        }
        port.handOff = { handOff, session in
            guard let id = UUID(uuidString: handOff.ticket) else { throw RunController.BindError.gone }
            try await RunController.shared.handOff(id, from: session, branch: handOff.branch, note: handOff.note, seq: handOff.seq)
        }
        port.pull = { ticket, session, repo, number, branch in
            guard let id = UUID(uuidString: ticket), RunController.shared.held(by: session)?.id == id else { throw RunController.BindError.gone }
            RunController.shared.reportPull(id, run: session, repo: "github.com/\(repo)", number: number, branch: branch)
        }
        port.bind = { ticket, session in
            guard let id = UUID(uuidString: ticket) else { throw RunController.BindError.gone }
            try await RunController.shared.bind(id, to: session)
        }
        port.jiraComment = { try await jira().comment($1, on: $0, key: $2) }
        port.jiraIssue = { try await jira().create($0, key: $1).id }
        port.slackReply = { item, text, _ in
            guard SlackInbox.shared.isSetUp else { throw SessionSources.Away(SessionSources.noSlack) }
            // The Inbox's own way: its key, and its rule for a reply that may be there already (`UnsettledReply`):
            // nothing more is sent in the thread until it was read again, whoever asks.
            guard SlackInbox.shared.item(item) != nil else { throw SessionSources.Away("That thread isn't in Slack's list any more.") }
            try await SlackInbox.shared.reply(item, text: text)
        }
        port.githubComment = { repo, number, body, key in _ = try await github(repo).comment(repo: repo, number: number, body: body, key: key) }
        port.githubReply = { repo, number, thread, body, key in _ = try await github(repo).reply(repo: repo, number: number, thread: thread, body: body, key: key) }
        port.githubPull = { pr, key in
            let repo = pr.repo.split(separator: "/").suffix(2).joined(separator: "/")
            return try await github(repo).openPR(pr, key: key).url
        }
        return port
    }

    private static func jira() throws -> any JiraMachine {
        guard let machine = JiraStore.shared.machine else { throw SessionSources.Away(SessionSources.noJira) }
        if let why = machine.offline { throw SessionSources.Away(why) }
        return machine
    }

    /// Asked again as it goes: a repository with no account is refused, never written as another's.
    private static func github(_ repo: String) throws -> MachineClient {
        guard MachineConnection.shared.isSetUp else { throw SessionSources.Away(SessionSources.noGitHub) }
        if case .refused(let why) = MachinePulls.shared.writer(repo) { throw SessionSources.Away(why) }
        return MachinePulls.shared.client()
    }
    #else
    static var live: ProposalPort { ProposalPort() }
    #endif
}
