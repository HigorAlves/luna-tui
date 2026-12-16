import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// What needs you, as one rule and one cache (`Inbox.needsYouCount`,
/// `InboxNeeds`): the band's badge, the header's "N need you" and Up next
/// agree, the cache is worked out once per change and again when the board,
/// the held requests or a chat's sections change; and the Inbox's chat tabs'
/// lifetimes and guards: ⌘↩ only in the box, Make a ticket never twice across
/// Macs, the thread and the drafts forgotten when they should be, A not
/// swallowed where it does nothing.
@MainActor
struct InboxNeedsTests {
    let now = Date()

    private func makeStore() -> BoardStore {
        let luna = try! LunaStore(mode: .local(.testHost), inMemory: true)
        return BoardStore(folders: ProjectFolders(defaults: nil))
    }

    private func makeSlack(items: [SlackItem] = [], setUp: Bool = true) -> SlackInbox {
        let slack = SlackInbox(clock: { Date() }, calendar: ChatTestCalendar.utc)
        slack.preview(state: setUp ? .connected : .notSetUp, items: items)
        return slack
    }

    private func makeTeams(items: [TeamsItem] = [], signedIn: Bool = false) -> TeamsInbox {
        let teams = TeamsInboxTests.make(wire: GraphWire(route: { _ in nil }), signedIn: false)
        teams.preview(state: signedIn ? .connected : .notSetUp, signedIn: signedIn, items: items)
        return teams
    }

    private func makeNeeds(store: BoardStore, held: HookServer.HeldRequests = HookServer.HeldRequests(), slack: SlackInbox,
                           teams: TeamsInbox, machine: InboxMachine = InboxMachine(reads: { .init() })) -> InboxNeeds {
        let sessions = AgentSessionStore(makeTransport: { _, _, _, _, _ in FakeTransport() }, held: held)
        let runs = RunController(store: { store }, sessions: sessions,
                                 catalog: HarnessCatalog(pluginsFile: URL(fileURLWithPath: "/nonexistent")), device: "mac-1")
        return InboxNeeds(store: store, runs: runs, sessions: sessions, held: held, slack: slack, teams: teams, machine: machine)
    }

    // MARK: - The machine's

    /// Its items are counted once, Teams beside them; Slack's own stay out while the machine's inbox lists them; off, nothing of it.
    @Test func theMachinesItemsAreCountedOnceAndTeamsStays() async throws {
        let store = makeStore()
        let slack = makeSlack(items: SlackStudy.items(now)), teams = makeTeams(items: TeamsStudy.items(now), signedIn: true)
        let before = makeNeeds(store: store, slack: slack, teams: teams).snapshot
        let machine = InboxMachine(reads: { .init(tickets: true, github: true, slack: true) })
        let needs = makeNeeds(store: store, slack: slack, teams: teams, machine: machine)
        #expect(needs.snapshot.machine == nil && needs.count == before.count)
        let generation = needs.generation, source = FakeInboxSource([InboxJSON.p0, InboxJSON.pr, InboxJSON.item(InboxJSON.taskKey)])
        machine.take(source)
        await settle(needs, past: generation)
        #expect(needs.snapshot.machine?.count == 3 && needs.snapshot.slack == nil && needs.count == 3 + InboxTeams.needingYou(teams.sections).count)
        #expect(needs.upNext?.title == "#incidents @mika" && needs.upNext?.tab == "all")
        let moved = needs.generation
        source.items = []
        await settle(needs, past: moved)
        #expect(needs.count == InboxTeams.needingYou(teams.sections).count)
        let off = needs.generation
        machine.take(nil)
        await settle(needs, past: off)
        #expect(needs.snapshot.machine == nil && needs.count == before.count)
    }

    /// Lets the cache's turn-later landing run.
    private func settle(_ needs: InboxNeeds, past generation: Int) async {
        for _ in 0..<50 where needs.generation == generation { await Task.yield() }
    }

    // MARK: - One rule

    @Test func upNextOpensTheOldestItemsTabNeverAnEmptyOne() {
        let slack = makeSlack(items: SlackStudy.items(now))
        let teams = makeTeams()
        let held = Inbox.Item(kind: .approval, taskId: UUID(), since: now, ticket: "LUNA-48", text: "wants to run xcodebuild test")
        #expect(Inbox.upNext(items: [held], board: Board(), slack: slack.sections, teams: teams.sections)?.tab == Inbox.Split.answer.rawValue,
                "this Mac has the oldest: its own split's tab")
        let quiet = makeStore()
        #expect(Inbox.upNextTab(board: quiet.board, slack: slack, teams: teams) == InboxSlack.tabId, "only Slack asks: Slack's tab")
        #expect(Inbox.upNextTab(board: quiet.board, slack: makeSlack(setUp: false), teams: teams) == Inbox.allTab, "nothing: All, never nil")
    }

    // MARK: - The keys

    @Test func commandReturnSendsOnlyFromTheReplyField() {
        #expect(InboxChat.sendsOnKey(command: true, fieldFocused: true, blocker: nil))
        #expect(!InboxChat.sendsOnKey(command: true, fieldFocused: false, blocker: nil), "⌘↩ elsewhere in the window posts nothing")
        #expect(!InboxChat.sendsOnKey(command: false, fieldFocused: true, blocker: nil), "↩ is a new line")
        #expect(!InboxChat.sendsOnKey(command: true, fieldFocused: true, blocker: "Write a reply first"))
    }

    @Test func pickingARowWithADraftAndPressingCommandReturnElsewherePostsNothing() async throws {
        var item = SlackStudy.items(now)[0]
        item.triage?.draft = "On it."
        let slack = makeSlack(items: [item])
        let pane = InboxSlackPane(slack: slack)
        pane.pick(item.id)
        #expect(pane.draft(item.id) == "On it." && pane.suggested.contains(item.id), "the model's draft is a suggestion in the box")
        // The list has the keys, not the box: ⌘↩ there isn't the box's, and Teams' own keys have no send.
        #expect(!InboxChat.sendsOnKey(command: true, fieldFocused: false, blocker: nil))
        #expect(InboxTeams.key(for: .return, command: true) == nil)
        #expect(slack.item(item.id)?.doneAt == nil, "nothing sent")
    }

    @Test func anApprovalSaysWhatItsToolAsks() {
        #expect(Inbox.ApprovalAsk(tool: "Bash") == .command && Inbox.ApprovalAsk(tool: "Bash").title == "Wants to run a command")
        #expect(Inbox.ApprovalAsk(tool: "Edit") == .files && Inbox.ApprovalAsk(tool: "MultiEdit").cardKind == .fileChange)
        let fetch = Inbox.ApprovalAsk(tool: "WebFetch")
        #expect(fetch.title == "Wants to use WebFetch" && fetch.cardKind == .command, "not a file change")
        #expect(Inbox.approvalLine(ApprovalInfo(sessionId: "s", tool: "Bash", command: "xcodebuild test")) == "wants to run xcodebuild test")
        #expect(Inbox.approvalLine(ApprovalInfo(sessionId: "s", tool: "Write", command: "Write · IslandState.swift"))
                == "wants to change files: Write · IslandState.swift")
        #expect(Inbox.approvalLine(ApprovalInfo(sessionId: "s", tool: "WebFetch", command: "WebFetch")) == "wants to use WebFetch")
    }

    // MARK: - Make a ticket, once across Macs

    @Test func aTicketAnotherMacMadeIsOpenedNotMadeAgain() throws {
        let store = makeStore()
        let item = SlackStudy.items(now)[0]
        let slack = makeSlack(items: [item])
        // Another Mac made it: the board synced, this Mac's link didn't.
        let there = store.addTask(title: "From Slack", source: .slack)
        store.edit(there.id) { $0.externalRef = InboxSlack.ref(item.id) }
        #expect(slack.item(item.id)?.linkedTicket == nil)
        guard case .open(let id, _) = InboxSlack.ticket(item, board: store.board) else { Issue.record("Open ticket"); return }
        #expect(id == there.id)
        #expect(store.board.tasks.count == 1)

        // Teams' the same.
        let post = TeamsStudy.items(now)[0]
        let teams = makeTeams(items: [post], signedIn: true)
        let made = store.addTask(title: "From Teams", source: .teams)
        store.edit(made.id) { $0.externalRef = InboxTeams.ref(post.id) }
        guard case .open(let tid, _) = InboxTeams.ticket(post, board: store.board) else { Issue.record("Open ticket"); return }
        #expect(tid == made.id)
        let teamsPane = InboxTeamsPane(teams: teams, other: slack)
        #expect(!teamsPane.makeTicket(post.id, store: store))
        #expect(store.board.tasks.count == 2)
    }

    // MARK: - Nothing outlives its use

    @Test func theThreadAndTheDraftsGoWhenTheyShould() async throws {
        let items = SlackStudy.items(now)
        let slack = makeSlack(items: items)
        slack.previewThreads = [items[0].id: [SlackMessage(ts: items[0].ts, author: items[0].author, text: "hi")]]
        let pane = InboxSlackPane(slack: slack)
        pane.pick(items[0].id)
        await pane.loadThread(items[0].id)
        #expect(pane.thread?.id == items[0].id)
        pane.pick(items[1].id)
        #expect(pane.thread == nil, "another row: the thread shown goes")
        pane.pick(items[0].id)
        await pane.loadThread(items[0].id)
        pane.left()
        #expect(pane.thread == nil, "the tab left: the thread goes")

        pane.setDraft(items[0].id, "mine")
        pane.setDraft(items[1].id, "also mine")
        await pane.done(items[0].id)
        #expect(pane.draft(items[0].id).isEmpty, "done: its draft goes")
        #expect(pane.draft(items[1].id) == "also mine")

        pane.windowClosed()
        #expect(pane.drafts.isEmpty && pane.thread == nil, "the window closed: nothing kept")

        // The machine going is heard.
        pane.setDraft(items[1].id, "again")
        slack.preview(state: .notSetUp, items: items)
        for _ in 0..<20 where !pane.drafts.isEmpty { await Task.yield() }
        #expect(pane.drafts.isEmpty, "the machine gone: every draft goes")
    }

    @Test func teamsDraftsGoOnSignOutAndDone() async throws {
        let items = TeamsStudy.items(now)
        let teams = makeTeams(items: items, signedIn: true)
        let pane = InboxTeamsPane(teams: teams, other: makeSlack(setUp: false))
        pane.setDraft(items[0].id, "mine")
        pane.setDraft(items[1].id, "too")
        await pane.done(items[0].id)
        #expect(pane.draft(items[0].id).isEmpty && pane.draft(items[1].id) == "too")
        teams.preview(state: .notSetUp, signedIn: false, items: items)
        for _ in 0..<20 where !pane.drafts.isEmpty { await Task.yield() }
        #expect(pane.drafts.isEmpty, "signed out: every draft goes")
    }

    @Test func theThreadIsReadAgainWhenANewMessageArrives() {
        var item = SlackStudy.items(now)[0]
        let before = InboxSlack.threadKey(item)
        #expect(InboxSlack.threadKey(item) == before, "nothing new: the same read")
        item.ts = SlackStudy.ts(now, minutesAgo: 0)
        #expect(InboxSlack.threadKey(item) != before, "a newer message: read again")
        var replied = SlackStudy.items(now)[0]
        replied.replies += 1
        #expect(InboxSlack.threadKey(replied) != before)
        #expect(InboxSlack.threadKey(nil) == nil)

        var post = TeamsStudy.items(now)[0]
        let teamsBefore = InboxTeams.threadKey(post)
        post.messageId = "newer"
        #expect(InboxTeams.threadKey(post) != teamsBefore)
    }
}
