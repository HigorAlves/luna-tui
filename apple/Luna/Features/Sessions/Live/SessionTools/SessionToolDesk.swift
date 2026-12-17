import Foundation
import LunaMachine

/// The session tools at work (`SessionToolList`): reads from the stores, the
/// ticket the machine says this session holds, the session's plan, and the
/// proposals that wait on you (`ProposalDesk`). Whose call it is, and which
/// ticket it holds, are resolved at each call, never when the run began, so a
/// session bound mid-way has its ticket's tools at once.
@MainActor
final class SessionToolDesk {
    static let shared = SessionToolDesk()

    /// The session tools flag: off, the tools are as if never built.
    static func isOn() -> Bool { FeatureFlags.shared.isOn(.sessionsPro) }
    /// On, and the machine keeps the board: the ticket tools are the machine's ticket's.
    static func holdsTickets() -> Bool { isOn() && BoardStore.shared.tickets != nil }
    nonisolated static let off = "Luna's session tools for the Harness's tickets are off."

    /// Who asks: a session Luna runs, or one outside it (through the mod).
    struct Caller {
        let session: UUID
        let who: String
        var folder: URL?
        /// Luna runs it: it may hold a ticket and keep a plan.
        var isOurs = true
    }

    private let sources: () -> SessionSources
    private let runs: () -> RunController
    private let sessions: () -> AgentSessionStore
    private let proposals: ProposalDesk
    private let store: () -> BoardStore
    private let checkout: @MainActor (URL?) async -> Checkout
    private var rate = ToolRate()
    private let now: () -> Date
    private let account: @MainActor (_ repo: String) -> Result<String?, SessionSources.Away>

    init(sources: @escaping () -> SessionSources = { .live }, runs: @escaping () -> RunController = { .shared }, sessions: @escaping () -> AgentSessionStore = { .shared },
         proposals: ProposalDesk? = nil, store: @escaping () -> BoardStore = { .shared },
         account: @escaping @MainActor (String) -> Result<String?, SessionSources.Away> = SessionToolDesk.writer,
         checkout: @escaping @MainActor (URL?) async -> Checkout = SessionToolDesk.checkout, now: @escaping () -> Date = Date.init) {
        self.now = now
        self.sources = sources
        self.runs = runs
        self.sessions = sessions
        self.proposals = proposals ?? .shared
        self.store = store
        self.account = account
        self.checkout = checkout
    }

    /// From the MCP host: the session is Luna's, found by its agent's id.
    static func call(_ name: String, json: String, agentSessionId: String?) async -> LunaMCPHost.ToolResult {
        let caller = await MainActor.run { () -> Caller? in
            guard let id = agentSessionId, let s = AgentSessionStore.shared.sessions.first(where: { $0.agentSessionId == id }) else { return nil }
            return Caller(session: s.id, who: "\(s.kind.displayName) in \(s.title)", folder: s.cwd)
        }
        guard let caller else { return .init(text: SessionAsks.notOurs, isError: true) }
        return await shared.call(name, json: json, caller: caller)
    }

    func call(_ name: String, json: String, caller: Caller) async -> LunaMCPHost.ToolResult {
        let args = (try? JSONDecoder().decode(WireValue.self, from: Data(json.utf8))) ?? [:]
        do {
            guard rate.take(name, session: caller.session, at: now()) else {
                throw ProposalRefusal("That is \(ToolRate.machine.contains(name) ? "\(ToolRate.machineAMinute) reads of the Harness" : "\(ToolRate.aMinute) calls") a minute: wait, and ask for less.")
            }
            if SessionToolList.reads.contains(name) { return .init(text: try await read(name, args, caller)) }
            if SessionToolList.own.contains(name) {
                let task = try held(caller)
                // What the user is handing over is what they read: nothing more is written into it.
                if name != "task_read", proposals.isHandingOver(MachineBoardMap.wire(task.id)) { throw ProposalRefusal("The ticket is being handed over: nothing more is written into it.") }
                switch name {
                case "task_pr": return try await reportPull(args, caller)
                case "task_update": return .init(text: try await update(args, caller))
                case "task_check": return .init(text: try await check(args, caller))
                default: return .init(text: try own(name, args, caller))
                }
            }
            switch name {
            case "plan_write": return .init(text: try writePlan(args, caller))
            case "proposal_status": return proposals.status(session: caller.session, id: args["id"]?.text.flatMap(UUID.init(uuidString:)))
            case "ticket_start_work": return try await startWork(args, caller)
            default:
                guard SessionToolList.proposals.contains(name) else { return .init(text: "No tool named \(name).", isError: true) }
                // Beside another and hidden: nobody would read its card.
                guard sessions().sessions.first(where: { $0.id == caller.session })?.sideOf == nil else { throw ProposalRefusal("A side question proposes nothing.") }
                let replacing = try args["replaces"]?.text.map { text -> UUID in
                    guard let id = UUID(uuidString: text) else { throw ProposalRefusal("replaces is a proposal's id.") }
                    return id
                }
                return await proposals.propose(try await content(name, args, caller), session: caller.session, who: caller.who, unverified: !caller.isOurs, replacing: replacing)
            }
        } catch let refusal as ProposalRefusal {
            return .init(text: refusal.words, isError: true)
        } catch {
            return .init(text: MachineBacking.words(error), isError: true)
        }
    }

    // MARK: Reads

    private func read(_ name: String, _ args: WireValue, _ caller: Caller) async throws -> String {
        let s = sources(), board = s.board()
        switch name {
        case "ticket_list":
            guard s.tickets() != nil else { throw SessionSources.Away(SessionSources.noTickets) }
            return SessionToolText.untrusted("the tickets' own titles", SessionToolText.list(listed(board, args).map { SessionToolText.ticket($0, board: board) }, empty: "No ticket."))
        case "ticket_read":
            let task = try ticket(args["ticket"]?.text, board, s)
            let id = MachineBoardMap.wire(task.id)
            var detail: TicketDetail?, diff: TicketDiff?, problem: String?
            do { detail = try await s.detail(id) } catch { problem = MachineBacking.words(error) }
            if args["diff"]?.bool == true || args["file"]?.text != nil {
                do { diff = try await s.diff(id, args["file"]?.text) } catch { problem = [problem, MachineBacking.words(error)].compactMap { $0 }.joined(separator: " ") }
            }
            return SessionToolText.ticket(task, board: board, ticket: s.tickets()?.tickets[id], detail: detail, diff: diff, problem: problem)
        case "pr_list":
            let repo = args["repo"]?.text
            let prs = try s.pulls().filter { p in repo.map { p.repo.caseInsensitiveCompare($0) == .orderedSame } ?? true }
            return SessionToolText.untrusted("GitHub", SessionToolText.list(prs.map { SessionToolText.pull($0) }, empty: "No open pull request."))
        case "pr_read":
            let pr = try Self.pull(args["pr"]?.text)
            let detail = try await s.pull(pr.repo, pr.number)
            var patch: GitHubFilePatch?
            if let file = args["file"]?.text { patch = try await s.patch(pr.repo, pr.number, file) }
            return SessionToolText.pull(detail, patch: patch)
        case "inbox_read":
            let now = Date()
            return SessionToolText.untrusted("the Inbox", SessionToolText.list(s.inbox().compactMap { SessionToolText.entry($0, served: s.served(), now: now) }, empty: "Nothing needs the user."))
        case "jira_search":
            let found = try await s.jiraSearch(try ProposalReader.needed(args["query"], "A query"), args["site"]?.text)
            return SessionToolText.untrusted("Jira", SessionToolText.list(found.map { SessionToolText.jira($0) }, empty: "No issue."))
        case "jira_read": return SessionToolText.jiraWhole(try await s.jiraIssue(try await issue(args["issue"]?.text, s)))
        case "slack_list": return SessionToolText.untrusted("Slack", SessionToolText.list(try s.slack().map { SessionToolText.slack($0) }, empty: "No thread waits on the user."))
        case "slack_read":
            let item = try slackItem(args["item"]?.text, s)
            return SessionToolText.thread(try await s.slackThread(item.id), item: SessionToolText.slack(item))
        case "backlog_list":
            let words = args["query"]?.text
            let items = try await s.backlog().filter { b in words.map { b.title.localizedCaseInsensitiveContains($0) || b.text.localizedCaseInsensitiveContains($0) } ?? true }
            return SessionToolText.untrusted("the backlog's sources", SessionToolText.list(items.map { SessionToolText.backlog($0) }, empty: "The backlog is empty."))
        case "plan_read":
            guard caller.isOurs, let session = sessions().sessions.first(where: { $0.id == caller.session }) else { throw ProposalRefusal(Self.onlyOurs) }
            let docs = SessionDocs.collect(session.messages, root: session.cwd, pendingPlan: nil)
            return SessionToolText.plan(docs.first { $0.kind == .plan }?.latest?.text, steps: session.plan)
        case "luna_search": return try await search(try ProposalReader.needed(args["query"], "A query"), s, board)
        default: return "No tool named \(name)."
        }
    }

    private func listed(_ board: Board, _ args: WireValue) -> [BoardTask] {
        let project = args["project"]?.text?.lowercased(), column = args["column"]?.text?.lowercased(), words = args["query"]?.text
        return board.tasks.filter { t in
            let p = board.project(t.projectId)
            return (project == nil || p?.name.lowercased() == project || p?.prefix.lowercased() == project)
                && (column == nil || BoardLogic.stage(of: t).name.lowercased() == column)
                && (words.map { t.title.localizedCaseInsensitiveContains($0) } ?? true)
        }.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Each place that answers; one that is away is said, never blanks the others.
    private func search(_ words: String, _ s: SessionSources, _ board: Board) async throws -> String {
        func has(_ texts: String...) -> Bool { texts.contains { $0.localizedCaseInsensitiveContains(words) } }
        var out: [String] = [], away: [String] = []
        if s.tickets() != nil {
            out += board.tasks.filter { has($0.title, $0.brief, board.displayId(of: $0) ?? "") }.prefix(20).map { "ticket · " + SessionToolText.ticket($0, board: board) }
        } else { away.append("tickets") }
        do { out += try s.pulls().filter { has($0.title, $0.id, $0.headRef) }.prefix(15).map { "pr · " + SessionToolText.pull($0) } } catch { away.append("GitHub") }
        do { out += try await s.jiraSearch(words, nil).prefix(15).map { "jira · " + SessionToolText.jira($0) } } catch { away.append("Jira") }
        do { out += try s.slack().filter { has($0.text, $0.author.name, $0.channel.name) }.prefix(15).map { "slack · " + SessionToolText.slack($0) } } catch { away.append("Slack") }
        do { out += try await s.backlog().filter { has($0.title, $0.text) }.prefix(15).map { "backlog · " + SessionToolText.backlog($0) } } catch { away.append("the backlog") }
        let found = SessionToolText.untrusted("several places", SessionToolText.list(out, empty: "Nothing found."))
        return away.isEmpty ? found : found + "\nNot searched (not the Harness's here, or away): \(OpsText.list(away))."
    }

    // MARK: Names

    private func ticket(_ named: String?, _ board: Board, _ s: SessionSources) throws -> BoardTask {
        guard s.tickets() != nil else { throw SessionSources.Away(SessionSources.noTickets) }
        guard let named = named?.trimmingCharacters(in: .whitespaces), !named.isEmpty else { throw ProposalRefusal("It needs a ticket: LUNA-14, or its id.") }
        let found = board.tasks.filter { t in
            MachineBoardMap.wire(t.id) == named.lowercased() || board.displayId(of: t)?.caseInsensitiveCompare(named) == .orderedSame
        }
        guard let task = found.first else { throw ProposalRefusal("The Harness has no ticket \(OutgoingText.line(named, max: 60)).") }
        guard found.count == 1 else { throw ProposalRefusal("Several tickets are named \(OutgoingText.line(named, max: 60)): use its id.") }
        return task
    }

    /// "owner/name#42", or its link on github.com.
    nonisolated static func pull(_ text: String?) throws -> (repo: String, number: Int) {
        let t = text?.trimmingCharacters(in: .whitespaces) ?? ""
        if let m = t.wholeMatch(of: /(?:github\.com\/)?([A-Za-z0-9._-]+)\/([A-Za-z0-9._-]+)#([0-9]{1,9})/) ?? t.wholeMatch(of: /https:\/\/github\.com\/([A-Za-z0-9._-]+)\/([A-Za-z0-9._-]+)\/pull\/([0-9]{1,9})\/?/),
           let number = Int(m.3), number > 0, ![".", ".."].contains(String(m.1)), ![".", ".."].contains(String(m.2)) {
            return ("\(m.1)/\(m.2)", number)
        }
        throw ProposalRefusal("It needs a pull request on github.com: owner/name#42.")
    }

    /// "owner/name" on github.com.
    nonisolated static func repo(_ text: String?) throws -> String {
        let t = text?.trimmingCharacters(in: .whitespaces) ?? ""
        guard let m = t.wholeMatch(of: /(?:github\.com\/)?([A-Za-z0-9._-]+)\/([A-Za-z0-9._-]+)/), ![".", ".."].contains(String(m.1)), ![".", ".."].contains(String(m.2)) else {
            throw ProposalRefusal("It needs a repository on github.com: owner/name.")
        }
        return "\(m.1)/\(m.2)"
    }

    private func issue(_ text: String?, _ s: SessionSources) async throws -> JiraRef {
        guard let typed = text.flatMap(JiraTyped.init) else { throw ProposalRefusal("It needs an issue: acme.atlassian.net/PLAT-12.") }
        if let site = typed.site { return JiraRef(site: site, key: typed.key) }
        // A key alone is never guessed at.
        let sites = Set(try await s.jiraSearch(typed.key, nil).filter { $0.key == typed.key }.compactMap(\.site))
        guard sites.count == 1, let site = sites.first else {
            throw ProposalRefusal(sites.isEmpty ? "No site has \(typed.key)." : "\(typed.key) is on \(OpsText.list(sites.sorted())): name its site.")
        }
        return JiraRef(site: site, key: typed.key)
    }

    private func slackItem(_ id: String?, _ s: SessionSources) throws -> SlackItem {
        guard let id, let item = try s.slack().first(where: { $0.id == id }) else { throw ProposalRefusal("No such thread: slack_list names them.") }
        return item
    }

    // MARK: Its own ticket

    nonisolated static let onlyOurs = "Only a session Luna runs has a plan and a ticket of its own."
    nonisolated static let unbound = "This session holds no ticket. ticket_start_work binds one, if the user wants it."

    /// The ticket the machine says this session holds, asked at each call.
    private func held(_ caller: Caller) throws -> BoardTask {
        guard caller.isOurs else { throw ProposalRefusal(Self.onlyOurs) }
        guard sources().tickets() != nil else { throw SessionSources.Away(SessionSources.noTickets) }
        guard let task = runs().held(by: caller.session) else { throw ProposalRefusal(Self.unbound) }
        return task
    }

    private func own(_ name: String, _ args: WireValue, _ caller: Caller) throws -> String {
        let task = try held(caller)
        func report(_ report: RunController.Report) throws {
            do { try runs().report(task, run: caller.session, report) } catch RunController.ReportError.badValue(let why) { throw ProposalRefusal(why) }
        }
        // A status and a pull request wait in the outbox; what changes the ticket itself is refused, never kept for later.
        if name == "task_comment", let why = store().readOnly { throw SessionSources.Away(why) }
        switch name {
        case "task_read":
            return SessionToolText.ticket(task, board: sources().board(), ticket: sources().tickets()?.tickets[MachineBoardMap.wire(task.id)])
        case "task_comment":
            try report(.comment(try ProposalReader.needed(args["body"], "A body")))
            return "Posted on the ticket."
        case "task_status":
            guard let state = args["state"]?.text.flatMap(RunState.init(rawValue:)) else { throw ProposalRefusal("state is working, waitingOnYou, blocked, done or failed.") }
            let reason = args["reason"]?.text.map { OutgoingText.line($0, max: 300) }, phase = args["phase"]?.text.map { OutgoingText.line($0, max: 60) }
            try report(.status(state, reason: reason, phase: phase))
            return "The ticket shows it."
        default: return "No tool named \(name)."
        }
    }

    /// Its own ticket's text, told to the machine as this session's edit (`editedBy`), one version at a time.
    private func update(_ args: WireValue, _ caller: Caller) async throws -> String {
        let task = try held(caller), id = MachineBoardMap.wire(task.id)
        if let why = store().readOnly { throw SessionSources.Away(why) }
        guard let source = sources().tickets(), let ticket = source.tickets[id], let seq = source.version(of: id) else { throw RunController.BindError.gone }
        let title = OutgoingText.line(args["title"]?.text ?? ""), text = try ProposalReader.text(args["description"], "The description")
        let criteria: [String]? = args["criteria"].map { $0.list.compactMap(\.text).map { OutgoingText.line($0) } }
        guard !title.isEmpty || text != nil || criteria != nil else { throw ProposalRefusal("Nothing to change: title, description or criteria.") }
        guard OutgoingText.fits(title, scalars: ProposalReader.titleLimit) else { throw ProposalRefusal("The title is longer than \(ProposalReader.titleLimit) characters.") }
        guard (criteria ?? []).count <= 30, (criteria ?? []).allSatisfy({ OutgoingText.fits($0, scalars: 500) }) else { throw ProposalRefusal("30 criteria at most, 500 characters each.") }
        var edits = task.runs.last { $0.id == caller.session }?.edits ?? SessionEdits(), changes: [String: WireValue] = [:]
        if !title.isEmpty, title != ticket.title { edits.note(title: ticket.title, title); changes["title"] = .string(title) }
        if let text, text != ticket.description ?? "" { edits.note(description: ticket.description ?? "", text); changes["description"] = .string(text) }
        if let criteria, criteria != ticket.criteria { edits.note(criteria: ticket.criteria, criteria); changes["criteria"] = .array(criteria.map(WireValue.string)) }
        guard !changes.isEmpty else { return "It says that already." }
        // What was there is kept before it goes.
        store().edit(task.id) { t in if let i = t.runs.lastIndex(where: { $0.id == caller.session }) { t.runs[i].edits = edits } }
        let before = Set(source.conflicts[id, default: []].map(\.id))
        do { _ = try await source.send(.init(ticket: id, changes: changes, seq: seq, session: MachineBoardMap.wire(caller.session))) } catch {
            // A session's words that were stopped are not kept as the user's to send again.
            for conflict in source.conflicts[id, default: []] where !before.contains(conflict.id) { source.dismiss(conflict: conflict.id, on: id) }
            throw error
        }
        return "Changed."
    }

    /// One of its own ticket's steps, ticked as this session's.
    private func check(_ args: WireValue, _ caller: Caller) async throws -> String {
        let task = try held(caller)
        if let why = store().readOnly { throw SessionSources.Away(why) }
        guard let index = args["index"]?.int, task.checklist.indices.contains(index) else { throw ProposalRefusal("It needs the subtask's index, from 0.") }
        let step = MachineBoardMap.wire(task.checklist[index].id), done = args["done"]?.bool ?? true, session = MachineBoardMap.wire(caller.session)
        guard let source = sources().tickets(), let seq = source.notes.subtasks[step].version else { throw ProposalRefusal("That step isn't there any more.") }
        if let kept = try await source.ask({ try await $0.editSubtask(ticket: MachineBoardMap.wire(task.id), step, ["done": .bool(done)], seq: seq, session: session) }) { source.keep(kept) }
        return done ? "Ticked." : "Unticked."
    }

    /// A folder as git has it now.
    struct Checkout: Equatable { var branch: String?; var remote: String?; var head: String? }

    /// Told at once only when Luna read it and it is this session's: the ticket's own repository, which is the folder's
    /// remote; open, made after the session took the ticket; on the folder's branch, at its commit. What the machine
    /// would refuse is refused here; the rest is a card, with the branch it is on.
    private func reportPull(_ args: WireValue, _ caller: Caller) async throws -> LunaMCPHost.ToolResult {
        let task = try held(caller), id = MachineBoardMap.wire(task.id), s = sources()
        let pr = try Self.pull(args["pr"]?.text), repo = "github.com/\(pr.repo)".lowercased()
        guard let own = s.tickets()?.tickets[id] else { throw RunController.BindError.gone }
        guard own.repo?.lowercased() == repo else { throw ProposalRefusal("It isn't in the ticket's own repository.") }
        let detail: PrDetail
        do { detail = try await s.pull(pr.repo, pr.number) } catch { throw SessionSources.Away("Luna couldn't read it, so it can't be reported: \(MachineBacking.words(error))") }
        guard detail.repo.lowercased() == pr.repo.lowercased(), detail.number == pr.number else { throw ProposalRefusal("GitHub answered another pull request.") }
        guard detail.state == .open else { throw ProposalRefusal("It is \(detail.state.rawValue), not open.") }
        let here = await checkout(caller.folder), head = OutgoingText.line(detail.facts.headRef)
        guard head == detail.facts.headRef else { throw ProposalRefusal("Its branch's name can't be shown.") }
        let taken = own.session?.takenAt.flatMap(MachineDate.read), made = detail.facts.createdAt.flatMap(MachineDate.read)
        var why: String?
        if detail.facts.fromFork != false { why = "Its branch is in a fork." }
        else if here.branch == nil { why = "Luna couldn't read which branch this session is on." }
        else if head != here.branch { why = "Its branch is \(head), and this session is on \(here.branch ?? "")." }
        else if here.remote?.lowercased() != repo { why = "This session's folder isn't a checkout of \(pr.repo)." }
        else if taken.flatMap({ t in made.map { $0 < t } }) ?? true { why = "It wasn't opened since this session took the ticket, as far as Luna can tell." }
        else if let sha = detail.facts.headSha, let mine = here.head, sha.lowercased() != mine.lowercased() { why = "Its last commit isn't the one this session's folder is at." }
        guard stillHeld(caller)?.id == task.id else { throw ProposalRefusal(Self.unbound) }
        guard let why else {
            runs().reportPull(task.id, run: caller.session, repo: "github.com/\(pr.repo)", number: pr.number, branch: head)
            return .init(text: "Told the Harness: it reads \(pr.repo)#\(pr.number) from now on.")
        }
        return await proposals.propose(ProposalContent(.reportPull(ticket: id, repo: pr.repo, number: pr.number, branch: head),
                                                       destination: "\(StartWork.name(task, board: s.board())) · \(pr.repo)#\(pr.number) · \(OutgoingText.line(detail.facts.title, max: 120)) · branch \(head)", because: why),
                                       session: caller.session, who: caller.who)
    }

    private func stillHeld(_ caller: Caller) -> BoardTask? { try? held(caller) }

    // MARK: The plan

    private func writePlan(_ args: WireValue, _ caller: Caller) throws -> String {
        guard caller.isOurs, sessions().sessions.contains(where: { $0.id == caller.session }) else { throw ProposalRefusal(Self.onlyOurs) }
        guard let markdown = args["markdown"]?.text else { throw ProposalRefusal("It needs markdown: the whole plan.") }
        guard markdown.utf8.count <= 200_000 else { throw ProposalRefusal("The plan is too long.") }
        let steps = (args["steps"]?.list ?? []).prefix(60).compactMap { step -> PlanStep? in
            let text = OutgoingText.line(step["text"]?.text ?? step.text ?? "", max: 300)
            return text.isEmpty ? nil : PlanStep(text: text, status: step["status"]?.text.flatMap(PlanStep.Status.init(rawValue:)) ?? .pending)
        }
        // The text itself is in the call the thread already holds: Docs reads it there (`DocWrite.plan`).
        sessions().setPlan(steps.isEmpty ? SessionPlan.fromChecklist(markdown) : steps, for: caller.session)
        return "Written: the user reads it in Docs, and its steps over the composer."
    }

    // MARK: Proposals

    private func names(_ caller: Caller) throws -> ProposalNames {
        guard let source = sources().tickets() else { throw SessionSources.Away(SessionSources.noTickets) }
        let projects = source.planner.projects.visible.values.filter { !$0.archived }.sorted { $0.name < $1.name }
        let own = caller.folder.flatMap { store().projectId(at: $0) }.map(MachineBoardMap.wire)
        return ProposalNames(projects: projects.map { .init(id: $0.id, name: $0.name, prefix: $0.prefix, repo: $0.repo) },
                             labels: Dictionary(MachineBoardMap.labelNames(source.planner).map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a }), own: own)
    }

    private func content(_ name: String, _ args: WireValue, _ caller: Caller) async throws -> ProposalContent {
        let s = sources()
        switch name {
        case "ticket_propose":
            let rows = try ProposalReader.tickets(args, names: try names(caller)).get()
            let projects = Set(rows.map { $0.projectName ?? "no project" }).sorted()
            return ProposalContent(.tickets(rows), destination: "The Harness · \(OpsText.list(projects))")
        case "ticket_handoff":
            let branch = OutgoingText.line(args["branch"]?.text ?? "")
            guard OutgoingText.fits(branch, scalars: 200) else { throw ProposalRefusal("branch is a branch's name.") }
            return try handOff(try held(caller), branch: branch.isEmpty ? nil : branch, note: try ProposalReader.text(args["note"], "The note"), session: caller.session, s)
        case "jira_propose": return try await jira(args, s)
        case "slack_propose":
            let item = try slackItem(args["item"]?.text, s)
            let words = try ProposalReader.needed(args["text"], "The reply's text")
            // Who is in a group message, as far as they wrote, when the machine doesn't say.
            var wrote: [String] = []
            if item.channel.kind == .mpim, item.machine.members == nil, let thread = try? await s.slackThread(item.id) {
                for m in thread.messages where !m.mine && !wrote.contains("\(m.author.name) (\(m.author.id))") { wrote.append("\(m.author.name) (\(m.author.id))") }
            }
            return ProposalContent(.slackReply(item: item.id, text: words),
                                   destination: SlackPlaceWords.destination(item, workspaces: s.slackWorkspaces(), wrote: wrote), answers: .init(from: "Slack", text: item.text))
        case "github_propose": return try await github(args, s)
        default: throw ProposalRefusal("No tool named \(name).")
        }
    }

    /// The ticket as the pipeline would start on it, with what this session made of it.
    private func handOff(_ task: BoardTask, branch: String?, note: String?, session: UUID, _ s: SessionSources) throws -> ProposalContent {
        let id = MachineBoardMap.wire(task.id)
        guard let source = s.tickets(), let ticket = source.tickets[id], let seq = source.version(of: id) else { throw RunController.BindError.gone }
        guard !source.pending.contains(id), source.conflicts[id] == nil else { throw ProposalRefusal("A change of the ticket is on its way, or was stopped: propose it once that is settled.") }
        let edits = task.runs.last { $0.id == session }?.edits ?? SessionEdits()
        let text = ProposalContent.HandOff.Text(title: ticket.title, description: ticket.description ?? "", criteria: ticket.criteria)
        let hidden = ProposalContent.HandOff.cannotShow(text)
        guard hidden.isEmpty else {
            throw ProposalRefusal("The ticket's \(OpsText.list(hidden)) has characters that can't be shown; clean the ticket first: the pipeline would start on what the user can't read.")
        }
        var changed: [ProposalContent.HandOff.Change] = []
        if let old = edits.title, old != ticket.title { changed.append(.init(field: "title", before: old)) }
        if let old = edits.description, old != ticket.description ?? "" { changed.append(.init(field: "description", before: old)) }
        if let old = edits.criteria, old != ticket.criteria { changed.append(.init(field: "criteria", before: old.joined(separator: "\n"))) }
        // What a session wrote elsewhere, by the machine's word: what was there isn't known here.
        for field in ticket.editedBySession where ["title", "description", "criteria"].contains(field) && !changed.contains(where: { $0.field == field }) { changed.append(.init(field: field, before: nil)) }
        return ProposalContent(.handOff(.init(ticket: id, branch: branch, note: note, text: text, changed: changed, seq: seq)),
                               destination: "\(s.board().displayId(of: task) ?? "The ticket") · the Harness's pipeline starts on it, as below")
    }

    /// A proposal on what it is about now; nil when it can't be made any more.
    func current(_ content: ProposalContent, session: UUID) -> ProposalContent? {
        guard case .handOff(let was) = content.act else { return content }
        guard let task = runs().held(by: session), MachineBoardMap.wire(task.id) == was.ticket else { return nil }
        return try? handOff(task, branch: was.branch, note: was.note, session: session, sources())
    }

    private func jira(_ args: WireValue, _ s: SessionSources) async throws -> ProposalContent {
        switch args["action"]?.text {
        case "comment":
            let body = try ProposalReader.needed(args["text"], "The comment's text")
            let found = try await s.jiraIssue(try await issue(args["issue"]?.text, s))
            guard let site = found.site else { throw ProposalRefusal("The Harness didn't say which site it is on.") }
            return ProposalContent(.jiraComment(JiraRef(site: site, key: found.key), body: body), destination: "Jira · \(site) · \(found.key) · \(OutgoingText.line(found.summary, max: 120))")
        case "create":
            guard let site = args["site"]?.text, let project = args["project"]?.text, let type = args["issueType"]?.text else { throw ProposalRefusal("A new issue needs site, project and issueType.") }
            let summary = OutgoingText.line(args["summary"]?.text ?? "")
            guard !summary.isEmpty, OutgoingText.fits(summary, scalars: ProposalReader.titleLimit) else { throw ProposalRefusal("A new issue needs a summary, \(ProposalReader.titleLimit) characters at most.") }
            let names = [site, project, type].map { OutgoingText.line($0) }
            guard names.allSatisfy({ !$0.isEmpty && OutgoingText.fits($0, scalars: 120) }) else { throw ProposalRefusal("A new issue needs site, project and issueType, as Jira names them.") }
            let new = MachineJiraNewIssue(site: names[0], project: names[1], issueType: names[2], summary: summary,
                                          description: try ProposalReader.text(args["description"], "The description") ?? "")
            return ProposalContent(.jiraIssue(new), destination: "Jira · \(new.site) · \(new.project) · \(new.issueType)")
        default: throw ProposalRefusal("action is comment or create.")
        }
    }

    private func github(_ args: WireValue, _ s: SessionSources) async throws -> ProposalContent {
        /// Who it goes as, or why it can't go at all: said before the card, asked again as it goes.
        func writer(_ repo: String) throws -> String { try account(repo).get().map { ", as \($0)" } ?? "" }
        switch args["action"]?.text {
        case "comment":
            let pr = try Self.pull(args["pr"]?.text), detail = try await s.pull(pr.repo, pr.number)
            return ProposalContent(.githubComment(repo: pr.repo, number: pr.number, body: try ProposalReader.needed(args["text"], "The comment's text")),
                                   destination: "GitHub · \(pr.repo)#\(pr.number) · \(OutgoingText.line(detail.facts.title, max: 120))\(try writer(pr.repo))")
        case "reply":
            let pr = try Self.pull(args["pr"]?.text), detail = try await s.pull(pr.repo, pr.number)
            guard let thread = detail.threads.first(where: { $0.id == args["thread"]?.text }) else { throw ProposalRefusal("No such thread: pr_read names them.") }
            let place = thread.path.map { " · \($0)" + (thread.line.map { ":\($0)" } ?? "") } ?? ""
            return ProposalContent(.githubReply(repo: pr.repo, number: pr.number, thread: thread.id, body: try ProposalReader.needed(args["text"], "The reply's text")),
                                   destination: "GitHub · \(pr.repo)#\(pr.number)\(place)\(try writer(pr.repo))", answers: thread.comments.last.map { .init(from: "GitHub", text: "\($0.author): \($0.body)") })
        case "open":
            let repo = try Self.repo(args["repo"]?.text), branch = OutgoingText.line(args["branch"]?.text ?? ""), title = OutgoingText.line(args["title"]?.text ?? "")
            guard !branch.isEmpty, OutgoingText.fits(branch, scalars: 200), !branch.hasPrefix("-") else { throw ProposalRefusal("It needs the branch, already on GitHub.") }
            guard !title.isEmpty, OutgoingText.fits(title, scalars: ProposalReader.titleLimit) else { throw ProposalRefusal("It needs a title, \(ProposalReader.titleLimit) characters at most.") }
            let base = args["base"]?.text.map { OutgoingText.line($0) }
            guard base.map({ !$0.isEmpty && OutgoingText.fits($0, scalars: 200) && !$0.hasPrefix("-") }) ?? true else { throw ProposalRefusal("base is a branch's name.") }
            let pr = GitHubOpenPR(repo: "github.com/\(repo)", branch: branch, title: title, body: try ProposalReader.text(args["body"], "The body"), base: base)
            return ProposalContent(.githubPull(pr), destination: "GitHub · \(repo) · \(branch) into \(base ?? "its default branch")\(try writer(repo))")
        default: throw ProposalRefusal("action is comment, reply or open.")
        }
    }

    // MARK: Start work

    /// Bound at once only when your own last message named exactly that ticket; else a card asks.
    private func startWork(_ args: WireValue, _ caller: Caller) async throws -> LunaMCPHost.ToolResult {
        guard caller.isOurs else { throw ProposalRefusal(Self.onlyOurs) }
        let s = sources(), board = s.board()
        let task = try ticket(args["ticket"]?.text, board, s)
        let name = StartWork.name(task, board: board)
        if runs().held(by: caller.session)?.id == task.id { return .init(text: "\(name) is already this session's: task_read reads it.") }
        if let blocked = runs().blockedBinding(task.id, session: caller.session) { throw blocked }
        if sessions().named(in: caller.session) == [task.id] {
            try await runs().bind(task.id, to: caller.session)
            return .init(text: "\(name) is this session's: task_read reads it. Report with task_status and task_comment.")
        }
        let content = ProposalContent(.startWork(ticket: MachineBoardMap.wire(task.id)), destination: "\(name) · \(OutgoingText.line(task.title, max: 120)) · held by this session until it is handed off or released")
        return await proposals.propose(content, session: caller.session, who: caller.who)
    }

    static func checkout(_ folder: URL?) async -> Checkout {
        guard let folder, !HookServer.isTestHost else { return Checkout() }
        func git(_ args: [String]) async -> String? {
            let said = try? await ComposerGit.run(["-C", folder.path] + args, in: folder).trimmingCharacters(in: .whitespacesAndNewlines)
            return said?.isEmpty == false ? said : nil
        }
        let remote = await git(["remote", "get-url", "origin"]).flatMap(GitHubRepoRef.parse(remote:))
        return Checkout(branch: await git(["symbolic-ref", "--short", "HEAD"]), remote: remote?.key, head: await git(["rev-parse", "HEAD"]))
    }

    /// Who a write on a repository goes as, or why it can't.
    static func writer(_ repo: String) -> Result<String?, SessionSources.Away> {
        #if APPSTORE
        return .failure(SessionSources.Away(SessionSources.noGitHub))
        #else
        guard MachineConnection.shared.isSetUp else { return .failure(SessionSources.Away(SessionSources.noGitHub)) }
        switch MachinePulls.shared.writer(repo) {
        case .login(let login): return .success(login)
        case .unsaid: return .success(nil)
        case .refused(let why): return .failure(SessionSources.Away(why))
        }
        #endif
    }
}
