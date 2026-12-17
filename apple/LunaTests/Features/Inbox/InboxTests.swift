import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// What this Mac holds for you on the machine's board (a held question or approval, a harness waiting on you), the
/// counts the band and the notch read, the old "Waiting on you" view and the Inbox's row walk. The machine's own gates
/// are `InboxMachineTests`'.
@MainActor
struct InboxTests {
    let now = Date(timeIntervalSince1970: 1_793_000_000)

    private func minutes(_ m: Double) -> Date { now.addingTimeInterval(-m * 60) }

    private func run(_ session: String, state: RunState?, startedMinutes: Double = 40, waitingMinutes: Double? = nil) -> BoardRun {
        var r = BoardRun(id: UUID(), agentSessionId: session, kind: .claudeCode, startedAt: minutes(startedMinutes), state: state)
        r.waitingSince = waitingMinutes.map(minutes)
        return r
    }

    // MARK: - What this Mac holds

    @Test func anAgentAskingIsAnItemAndOneAtWorkIsNot() {
        var t = BoardTask(number: 48, title: "Board: fixed stages", columnId: BoardStage.build.rawValue, order: 1)
        t.runs = [run("s-48", state: .waitingOnYou, waitingMinutes: 5)]
        let b = Board()
        var f = Inbox.Facts()
        f.states[t.id] = .waitingOnYou
        #expect(Inbox.item(for: t, board: b, facts: f, now: now)?.kind == .waiting)
        f.states[t.id] = .working
        #expect(Inbox.item(for: t, board: b, facts: f, now: now) == nil, "an agent at work: nothing is yours yet")
    }

    // MARK: - Through HookServer's queue

    /// The live facts: held requests matched to their tickets by the run's session, through `HookServer.HeldRequests`.
    @Test func heldRequestsReachTheirTicketsThroughTheQueue() {
        let luna = try! LunaStore(mode: .local(.testHost), inMemory: true)
        let store = BoardStore(folders: ProjectFolders(defaults: nil))
        let held = HookServer.HeldRequests()
        let fake = FakeTransport()
        let sessions = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake }, held: held)
        let runs = RunController(store: { store }, sessions: sessions, catalog: HarnessCatalog(pluginsFile: URL(fileURLWithPath: "/nonexistent")),
                                 device: "mac-1")
        let p = store.addProject(named: "luna-notch")
        let asks = store.addTask(title: "Asks", column: BoardStage.build.rawValue, project: p.id)
        let wants = store.addTask(title: "Wants", column: BoardStage.build.rawValue, project: p.id)
        let other = store.addTask(title: "Someone else's", column: BoardStage.build.rawValue, project: p.id)
        store.edit(asks.id) { $0.runs = [self.run("s-a", state: .waitingOnYou, waitingMinutes: 3)] }
        store.edit(wants.id) { $0.runs = [self.run("s-w", state: .waitingOnYou, waitingMinutes: 9)] }
        store.edit(other.id) { $0.runs = [self.run("s-o", state: .working)] }
        held.questions = [PendingQuestion(sessionId: "s-a", header: "Auth", question: "Keep it?", options: ["Yes", "No"])]
        held.approvals = [ApprovalInfo(sessionId: "s-w", tool: "Bash", command: "rm -rf build"),
                          ApprovalInfo(sessionId: "terminal-session", tool: "Bash", command: "ls")]
        let f = Inbox.facts(board: store.board, runs: runs, held: held)
        #expect(f.questions[asks.id]?.question == "Keep it?" && f.approvals[wants.id]?.command == "rm -rf build")
        #expect(f.approvals.count == 1, "a terminal's request with no ticket stays the notch's")
        let items = Inbox.asks(board: store.board, facts: f, now: Date())
        #expect(items.map(\.kind) == [.approval, .question], "oldest first: the approval has waited 9 minutes")
        #expect(items[0].text == "wants to run rm -rf build" && items[0].approval?.sessionId == "s-w")
        #expect(items[1].text == "asks: “Keep it?”" && items[1].question?.sessionId == "s-a")
        #expect(!items.contains { $0.taskId == other.id })
        held.questions = []
        let after = Inbox.asks(board: store.board, facts: Inbox.facts(board: store.board, runs: runs, held: held), now: Date())
        #expect(after.first { $0.taskId == asks.id }?.kind == .waiting, "answered elsewhere, the run's own word stays until its turn goes on")
    }

    // MARK: - The old view

    @Test func theOldWaitingOnYouViewOpensTheInbox() {
        var f = BoardLogic.Filter(query: "hooks")
        f.runs = [.waiting]
        f.view = "Waiting on you"
        #expect(Inbox.opensInbox(f))
        #expect(Inbox.leavingOldView(f) == BoardLogic.Filter(query: "hooks"), "its token goes, the search stays")
        #expect(Inbox.opensInbox(view: " waiting on you "), "a saved view by that name, from before it was reserved")
        #expect(!Inbox.opensInbox(BoardSidebar.filter(for: .running)))
        #expect(Inbox.leavingOldView(BoardSidebar.filter(for: .due)) == BoardSidebar.filter(for: .due))
        #expect(BoardSavedView.isReserved("Waiting on you"), "no new view takes its name")
        // A saved view's filter by hand (runs: waiting on you) is the user's and stays a filter.
        var byHand = BoardLogic.Filter(); byHand.runs = [.waiting]
        #expect(!Inbox.opensInbox(byHand))
    }

    @Test func theNavigatorsBands() {
        let nav = BoardNavigator()
        #expect(nav.band == .board && !nav.today)
        nav.today = true
        #expect(nav.band == .today)
        nav.showInbox(tab: "failed")
        #expect(nav.takeInbox() && !nav.takeInbox() && nav.inboxTab == "failed" && nav.ritual == nil, "the Inbox is a mode of the window, asked once")
        nav.today = false
        #expect(nav.band == .board)
    }

    // MARK: - Keys

    @Test func theInboxRowWalk() {
        #expect(InboxKeys.step(["a", "b", "c"], from: "b", down: true) == "c" && InboxKeys.step(["a", "b", "c"], from: "c", down: true) == "c")
        #expect(InboxKeys.step(["a", "b"], from: nil, down: true) == "a" && InboxKeys.step(["a", "b"], from: "gone", down: false) == "b")
        #expect(InboxKeys.step([], from: nil, down: true) == nil)
        #expect(BoardKeys.worksInInbox(.todayMode) && BoardKeys.worksInInbox(.inboxMode) && !BoardKeys.worksInInbox(.delete))
    }

    @Test func theNotchCountsTheInbox() {
        var i = UpNext.Inputs(now: now)
        i.inbox = (3, "Board: fixed stages", "Approve")
        let line = UpNext.lines(i).first
        #expect(line?.text == "3 need you" && line?.destination == .inbox && line?.kind == .waitingTicket)
        i.inbox = (0, "", "")
        #expect(UpNext.lines(i).isEmpty)
    }
}
