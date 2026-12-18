import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// What needs you, as one rule and one cache (`InboxNeeds`): the band's badge, the header's "N need you" and
/// Up next agree, and the cache is worked out once per change; and what an approval says of its tool.
@MainActor
struct InboxNeedsTests {
    let now = Date()

    private func makeStore() -> BoardStore {
        return BoardStore(folders: ProjectFolders(defaults: nil))
    }

    private func makeNeeds(store: BoardStore, held: HookServer.HeldRequests = HookServer.HeldRequests(),
                           machine: InboxMachine = InboxMachine(reads: { .init() })) -> InboxNeeds {
        let sessions = AgentSessionStore(makeTransport: { _, _, _, _, _ in FakeTransport() }, held: held)
        let runs = RunController(store: { store }, sessions: sessions,
                                 catalog: HarnessCatalog(pluginsFile: URL(fileURLWithPath: "/nonexistent")), device: "mac-1")
        return InboxNeeds(store: store, runs: runs, sessions: sessions, held: held, machine: machine)
    }

    /// Lets the cache's turn-later landing run.
    private func settle(_ needs: InboxNeeds, past generation: Int) async {
        for _ in 0..<50 where needs.generation == generation { await Task.yield() }
    }

    // MARK: - The machine's

    /// Its items are counted once; off, nothing of it.
    @Test func theMachinesItemsAreCountedOnce() async throws {
        let store = makeStore()
        let before = makeNeeds(store: store).snapshot
        let machine = InboxMachine(reads: { .init(tickets: true, github: true) })
        let needs = makeNeeds(store: store, machine: machine)
        #expect(needs.snapshot.machine == nil && needs.count == before.count)
        let generation = needs.generation, source = FakeInboxSource([InboxJSON.p0, InboxJSON.pr, InboxJSON.item(InboxJSON.taskKey)])
        machine.take(source)
        await settle(needs, past: generation)
        #expect(needs.snapshot.machine?.count == 3 && needs.count == 3)
        #expect(needs.upNext?.title == "acme/app#9 Fix the outage" && needs.upNext?.tab == "all")
        let moved = needs.generation
        source.items = []
        await settle(needs, past: moved)
        #expect(needs.count == before.count)
        let off = needs.generation
        machine.take(nil)
        await settle(needs, past: off)
        #expect(needs.snapshot.machine == nil && needs.count == before.count)
    }

    // MARK: - One rule

    @Test func upNextOpensTheOldestItemsTab() {
        let held = Inbox.Item(kind: .approval, taskId: UUID(), since: now, ticket: "LUNA-48", text: "wants to run xcodebuild test")
        #expect(Inbox.upNext(items: [held], board: Board())?.tab == Inbox.Split.answer.rawValue, "this Mac has the oldest: its own split's tab")
        #expect(Inbox.upNext(items: [], board: Board()) == nil, "nothing: no line, and the tab falls back to All")
    }

    // MARK: - The words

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
}
