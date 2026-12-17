import Foundation
import LunaMachine

/// What `@` can name in a session's composer, read from what Luna already
/// holds: the board's tickets, the GitHub poll's pull requests, your Jira
/// issues, Slack's and Teams' open threads. Each source only behind its own
/// gate (`BoardStore.shown`, the poll's snapshot, `JiraStore.canRead`,
/// `SlackInbox.isSetUp`, `TeamsInbox.isSetUp`): off, it is neither offered
/// nor read. Nothing is fetched for the list; on send a Jira issue is read
/// whole (its comments too), the rest is written from memory
/// (`SessionMentions`) and goes as the message's context, never stored.
@MainActor
enum MentionSources {
    /// The rows, read on the keystroke: the session's own ticket first, then
    /// its project's, then the rest of the open board; pull requests; Jira;
    /// Slack; Teams. `query` adds a Jira key typed but not among yours.
    static func candidates(query: String, folder: URL?, session: UUID?, stores: MentionStores = MentionStores()) -> [MentionCandidate] {
        var rows: [MentionCandidate] = []
        let board = stores.board.board
        let project = folder.flatMap { stores.projects.project(at: $0) }
        let open = board.tasks.filter { !$0.isDone }
        func weight(_ t: BoardTask) -> Int {
            if let session, t.runs.contains(where: { $0.id == session }) { return 0 }
            return project != nil && t.projectId == project ? 1 : 2
        }
        rows += open.sorted { (weight($0), $1.updatedAt) < (weight($1), $0.updatedAt) }
            .map { SessionMentions.candidate(task: $0, board: board) }
        if let snapshot = stores.island.githubSnapshot {
            rows += GitInbox.pulls(snapshot).map(SessionMentions.candidate(pull:))
        }
        let jira = stores.jira
        if jira.canRead {
            let issues = jira.assigned + jira.doneThisWeek
            rows += issues.map { SessionMentions.candidate(jira: $0, site: stores.jiraWindow.siteTag(of: $0)) }
            let typed = query.uppercased()
            if JiraKey.isValid(typed), !issues.contains(where: { $0.key == typed }), board.tasks.allSatisfy({ board.displayId(of: $0) != typed }) {
                rows.append(MentionCandidate(token: typed, title: "Read from Jira when sent", detail: "Jira", symbol: "ticket", ref: .jira(typed)))
            }
        }
        let slack = stores.slack
        if slack.isSetUp {
            rows += slack.items.values.filter { $0.doneAt == nil && !$0.text.isEmpty }
                .sorted { $0.arrivedAt > $1.arrivedAt }.map(SessionMentions.candidate(slack:))
        }
        let teams = stores.teams
        if teams.isSetUp {
            rows += teams.items.values.filter { $0.doneAt == nil && !$0.text.isEmpty }
                .sorted { $0.arrivedAt > $1.arrivedAt }.map(SessionMentions.candidate(teams:))
        }
        return SessionMentions.unique(rows)
    }

    /// The mentions a message names: the picks still in the words, and a key
    /// typed by hand that one source alone knows.
    static func resolve(_ text: String, picked: [SessionMention], stores: MentionStores = MentionStores()) -> [SessionMention] {
        var named = SessionMentions.kept(picked, in: text)
        let board = stores.board.board
        let jira = stores.jira
        for key in SessionMentions.typedKeys(in: text) where !named.contains(where: { $0.token == key }) {
            let task = board.tasks.first { board.displayId(of: $0) == key }?.id
            let jiraKnows = jira.canRead && (jira.issue(key) != nil || JiraKey.project(of: key).flatMap { jira.project(forJiraKey: $0) } != nil)
            // One of the machine's is named whole, once it is the only one with the key.
            let resolved = SessionMentions.resolveTyped(key, task: task, jiraKnows: jiraKnows).map { $0 == .jira(key) ? .jira(jira.issue(key)?.id ?? key) : $0 }
            if let ref = resolved, !named.contains(where: { $0.ref == ref }) {
                named.append(SessionMention(token: key, ref: ref))
            }
        }
        return named
    }

    /// What a message takes to its session: the mentions it names (drawn as
    /// cards in the thread), and what goes after the words — each one written
    /// for the agent and cut to its share, then the repository's `#N`.
    /// `session` is the one being written to: what `#M3` names comes from its own prompts.
    static func prepare(_ text: String, picked: [SessionMention], folder: URL?, kind: AgentKind,
                        session: UUID? = nil, stores: MentionStores = MentionStores()) async -> (context: String, mentions: [SessionMention]) {
        let named = resolve(text, picked: picked, stores: stores)
        let tokens = SessionMentions.itemTokens(kind: kind)
        var entries: [MentionEntry] = []
        for m in named {
            if let body = await body(m.ref, tokens: tokens, stores: stores) {
                entries.append(MentionEntry(token: m.token, kind: m.ref.source.kind, body: body, untrusted: untrusted(m.ref, stores: stores)))
            }
        }
        var numbered = ""
        if let session, stores.flags.isOn(.sessionsPro), let own = stores.sessions.sessions.first(where: { $0.id == session }) {
            numbered = SessionMentions.context(references: SessionMentions.messageReferences(in: text), messages: own.messages, tokens: tokens)
        }
        return (SessionMentions.block(entries, tokens: tokens) + numbered + Self.numbered(stores.githubMentions.context(for: text, in: folder), on: stores.flags.isOn(.sessionsPro)), named)
    }

    /// What others wrote, while the session tools are on: the same mark, by the same rule, their own reads carry.
    private static func untrusted(_ ref: MentionRef, stores: MentionStores) -> String? {
        guard stores.flags.isOn(.sessionsPro) else { return nil }
        guard case .task(let id) = ref else { return mark(ref, task: nil, ticket: nil) }
        let store = stores.board
        return mark(ref, task: store.task(id), ticket: store.tickets?.tickets[MachineBoardMap.wire(id)])
    }

    /// Whose words a mention is made of; nil for the user's own.
    nonisolated static func mark(_ ref: MentionRef, task: BoardTask?, ticket: MachineTicket?) -> String? {
        switch ref {
        case .jira: "Jira"
        case .slack: "Slack"
        case .teams: "Teams"
        case .pull: "GitHub"
        case .session: "another session"
        case .task:
            if let task { SessionToolText.isPersons(task, ticket) ? nil : SessionToolText.source(task, ticket) } else { "the ticket" }
        }
    }

    /// What `#12` is, marked while the tools are on.
    nonisolated static func numbered(_ text: String, on: Bool) -> String {
        on && !text.isEmpty ? "\n\n" + SessionToolText.untrusted("GitHub", text.trimmingCharacters(in: .whitespacesAndNewlines)) : text
    }

    /// The cards of Jira issues read at send, by mention: memory only, gone at quit.
    private static var readCards: [MentionRef: MentionCardModel] = [:]

    /// A mention's card in the thread, from what is held now: nil when its
    /// source is off or the thing is gone (the card then says so).
    static func card(_ ref: MentionRef, stores: MentionStores = MentionStores()) -> MentionCardModel? {
        switch ref {
        case .task(let id):
            let board = stores.board.board
            return board.tasks.first { $0.id == id }.map { MentionCardModel.ticket($0, board: board, now: Date()) }
        case .pull(let id):
            guard let snapshot = stores.island.githubSnapshot else { return nil }
            return GitInbox.pulls(snapshot).first { $0.id == id }.map(MentionCardModel.pull)
        case .jira(let key):
            guard stores.jira.canRead else { return nil }
            return readCards[ref] ?? stores.jira.issue(key).map(MentionCardModel.jira)
        case .slack(let id):
            guard stores.slack.isSetUp, let item = stores.slack.item(id) else { return nil }
            return MentionCardModel.slack(item)
        case .teams(let id):
            guard stores.teams.isSetUp, let item = stores.teams.item(id), item.hydrated else { return nil }
            return MentionCardModel.teams(item)
        case .session(let id):
            return stores.sessions.sessions.first { $0.id == id }.map(MentionCardModel.session)
        }
    }

    /// A card clicked: where the thing lives in the window (the ticket on the
    /// board, the pull request in Git, the issue in Jira, the thread's Inbox tab).
    static func open(_ ref: MentionRef, stores: MentionStores = MentionStores()) {
        let nav = stores.navigator
        switch ref {
        case .task(let id): nav.show(task: id)
        case .pull(let id): if let url = SessionMentions.pullURL(id) { nav.open(pullRequest: url) }
        case .jira(let key): nav.showJira(issue: key)
        case .slack: nav.showInbox(tab: InboxSlack.tabId)
        case .teams: nav.showInbox(tab: InboxTeams.tabId)
        case .session(let id): nav.show(session: id.uuidString)
        }
    }

    /// An issue of the machine's, read whole there. A key alone that several sites have is said, never guessed.
    static func machineBody(_ id: String, ref: MentionRef, store: JiraStore, tokens: Int) async -> String {
        let key = JiraRef(id: id)?.key ?? id
        func cannot(_ why: String) -> String { "Jira issue \(key): Luna couldn't read it (\(why))." }
        guard let machine = store.machine else { return cannot(JiraMachineWords.unreachable) }
        do {
            let found: JiraRef
            if let named = JiraRef(id: id) { found = named } else {
                let hits = try await machine.search(key, site: nil).filter { $0.key == key }.compactMap(\.ref)
                guard hits.count <= 1 else { return cannot("it is on several sites: \(hits.map(\.site).joined(separator: ", "))") }
                guard let only = hits.first else { return cannot("no site has it") }
                found = only
            }
            let issue = try await machine.issue(found)
            readCards[ref] = MentionCardModel.jira(issue)
            return SessionMentions.context(jira: issue, tokens: tokens)
        } catch {
            // What the list held stands in, without the description it never had.
            return (store.issue(id).map { SessionMentions.context(jira: $0, tokens: tokens) + "\n\n" } ?? "") + cannot(JiraMachineWords.words(error))
        }
    }

    /// One mention for the agent, from what is held now; nil when its source
    /// is off or the thing is gone.
    private static func body(_ ref: MentionRef, tokens: Int, stores: MentionStores) async -> String? {
        switch ref {
        case .task(let id):
            let board = stores.board.board
            return board.tasks.first { $0.id == id }.map { SessionMentions.context(task: $0, board: board) }
        case .pull(let id):
            guard let snapshot = stores.island.githubSnapshot else { return nil }
            return GitInbox.pulls(snapshot).first { $0.id == id }.map(SessionMentions.context(pull:))
        case .jira(let key):
            let store = stores.jira
            guard store.canRead, !HookServer.isTestHost else { return nil }
            return await machineBody(key, ref: ref, store: store, tokens: tokens)
        case .slack(let id):
            guard stores.slack.isSetUp, let item = stores.slack.item(id) else { return nil }
            return SessionMentions.context(slack: item)
        case .teams(let id):
            guard stores.teams.isSetUp, let item = stores.teams.item(id), item.hydrated else { return nil }
            return SessionMentions.context(teams: item)
        case .session(let id):
            // Written from what the window holds of it now; nothing is read from disk.
            return stores.sessions.sessions.first { $0.id == id }.map { SessionMentions.context(session: $0) }
        }
    }
}

/// What `MentionSources` reads, handed in once: a call passes none and gets Luna's own.
@MainActor
struct MentionStores {
    var board: BoardStore = .shared
    var projects: ProjectFolders = .shared
    var island: IslandState = .shared
    var jira: JiraStore = .shared
    var jiraWindow: JiraWindow = .shared
    var slack: SlackInbox = .shared
    var teams: TeamsInbox = .shared
    var flags: FeatureFlags = .shared
    var sessions: AgentSessionStore = .shared
    var githubMentions: GitHubMentions = .shared
    var navigator: BoardNavigator = .shared
}
