import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A ticket's run: Start in the project's folder with the ticket's
/// variables, the frame while it waits, the comment at each turn's end, a
/// reply that continues it, and a harness's reports for its own ticket only.
@MainActor
@Suite(.tags(.process))
struct RunControllerTests {
    private struct Rig {
        let store: BoardStore
        let sessions: AgentSessionStore
        let fake: FakeTransport
        let runs: RunController
        let project: BoardProject
        /// HookServer's queue, as the sessions read it.
        let held: HookServer.HeldRequests
    }

    private func make(folder: Bool = true) -> Rig {
        let store = BoardStore(folders: ProjectFolders(defaults: nil))
        let fake = FakeTransport()
        let held = HookServer.HeldRequests()
        let sessions = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake }, held: held)
        let runs = RunController(store: { store }, sessions: sessions, catalog: HarnessCatalog(pluginsFile: URL(fileURLWithPath: "/nonexistent")),
                                 device: "mac-1")
        let project = store.addProject(named: "luna-notch", folder: folder ? URL(fileURLWithPath: "/Users/me/Developer/luna-notch") : nil)
        return Rig(store: store, sessions: sessions, fake: fake, runs: runs, project: project, held: held)
    }

    @Test func startRunsTheRecipeInTheFolderWithTheTicketsVariables() async throws {
        let rig = make()
        let t = rig.store.addTask(title: "Resume sessions", brief: "Use --resume.", project: rig.project.id, checklist: ["row comes back"])
        rig.store.edit(t.id) { $0.number = 1 }
        let id = try await rig.runs.launch(t.id)
        #expect(rig.fake.sent == ["Resume sessions\n\nUse --resume.\n\nAcceptance:\n- [ ] row comes back"])
        #expect(rig.fake.environment["LUNA_TASK"] == t.id.uuidString && rig.fake.environment["LUNA_TICKET"] == "LUNA-1")
        #expect(rig.fake.environment["LUNA_TASK_TOKEN"]?.isEmpty == false)
        let session = try #require(rig.sessions.sessions.first { $0.id == id })
        #expect(session.cwd.path == "/Users/me/Developer/luna-notch")
        let ticket = try #require(rig.store.task(t.id))
        #expect(ticket.runs.map(\.id) == [id] && ticket.runs[0].harnessId == HarnessRecipe.claudeCodeId && ticket.runs[0].deviceId == "mac-1")
        #expect(ticket.comments.first?.body == "You pressed Start · Claude Code")
        #expect(rig.runs.hasLiveRun(ticket) && rig.runs.state(of: ticket) == .working)
    }

    /// A fake worktree maker: records the worktrees asked for, makes nothing.
    @MainActor private final class Worktrees {
        var made: [RunFolder.Worktree] = []
        var seam: RunWorktrees {
            RunWorktrees(enabled: { true }, branches: { _ in ["main"] }, exists: { _ in false },
                         add: { [self] w in made.append(w) }, jiraPattern: { _ in nil })
        }
    }

    @Test func neverKeepsTheRunInTheProjectAndOffMakesNothing() async throws {
        let rig = make()
        let made = Worktrees()
        rig.runs.worktrees = made.seam
        rig.store.editProject(rig.project.id) { $0.runWorktree = .never }
        let t = rig.store.addTask(title: "T", column: BoardStage.plan.rawValue, project: rig.project.id)
        _ = try await rig.runs.launch(t.id)
        rig.store.editProject(rig.project.id) { $0.runWorktree = .always }
        rig.runs.worktrees = .off
        let u = rig.store.addTask(title: "U", column: BoardStage.plan.rawValue, project: rig.project.id)
        _ = try await rig.runs.launch(u.id)
        #expect(made.made.isEmpty)
        #expect(rig.store.task(u.id)?.runs.last?.worktree == nil)
        #expect(RunWorktrees.live.enabled() == false, "never in the test host")
    }

    @Test func aHeldApprovalFramesTheTicketAndATurnsEndPostsWhereItStands() async throws {
        let rig = make()
        let t = rig.store.addTask(title: "T", project: rig.project.id)
        _ = try await rig.runs.launch(t.id)
        rig.fake.feed.yield(.started(sessionId: "s-run"))
        await eventually("session id heard") { rig.sessions.sessions.first?.agentSessionId == "s-run" }
        rig.held.approvals = [ApprovalInfo(sessionId: "s-run", tool: "Bash", command: "xcodebuild test")]
        await eventually("waiting on you") { rig.store.task(t.id).map { rig.runs.state(of: $0) == .waitingOnYou } == true }
        var ticket = try #require(rig.store.task(t.id))
        #expect(rig.runs.state(of: ticket) == .waitingOnYou && rig.runs.waiting(in: rig.store.board) == [t.id])
        #expect(ticket.runs.last?.waitingReason == "Wants to run xcodebuild test")
        rig.fake.feed.yield(.message("Done: the suite is green.\nNext: QA."))
        rig.fake.feed.yield(.turnEnded(TurnSummary()))
        await eventually("summary") { rig.store.task(t.id)?.comments.contains { $0.kind == .summary } == true }
        ticket = try #require(rig.store.task(t.id))
        #expect(!BoardLogic.isWaitingOnYou(rig.runs.state(of: ticket)), "the turn ended: the frame comes off")
        let summary = try #require(ticket.comments.last { $0.kind == .summary })
        #expect(summary.body == "Done: the suite is green.\nNext: QA." && summary.author == .agent && summary.name == "Claude Code")
    }

    @Test func aHarnessThatCommentedIsNotRepeatedAtTheTurnsEnd() async throws {
        let rig = make()
        let t = rig.store.addTask(title: "T", project: rig.project.id)
        _ = try await rig.runs.launch(t.id)
        let token = try #require(rig.fake.environment["LUNA_TASK_TOKEN"])
        try rig.runs.report(token: token, task: t.id.uuidString, .comment("Implement done. PR #28 is a draft."))
        rig.fake.feed.yield(.message("ok"))
        rig.fake.feed.yield(.turnEnded(TurnSummary()))
        await eventually("the turn ended") { rig.sessions.sessions.first?.status == .idle }
        let summaries = rig.store.task(t.id)!.comments.filter { $0.kind == .summary }
        #expect(summaries.map(\.body) == ["Implement done. PR #28 is a draft."])
    }

    @Test func theWaitingGateStartsWhenARunFirstWaits() {
        var run = BoardRun(id: UUID(), agentSessionId: nil, kind: .claudeCode, startedAt: Date())
        RunController.markWaiting(&run, waiting: true)
        let since = run.waitingSince
        #expect(since != nil)
        RunController.markWaiting(&run, waiting: true)
        #expect(run.waitingSince == since, "still waiting: the clock keeps its start")
        RunController.markWaiting(&run, waiting: false)
        #expect(run.waitingSince == nil)
    }

    @Test func aHarnessReportsOnlyItsOwnTicketAndNeverMovesItToDone() async throws {
        let rig = make()
        let t = rig.store.addTask(title: "T", column: BoardStage.plan.rawValue, project: rig.project.id, checklist: ["a", "b"])
        let other = rig.store.addTask(title: "Other", project: rig.project.id)
        _ = try await rig.runs.launch(t.id)
        let token = try #require(rig.fake.environment["LUNA_TASK_TOKEN"])
        #expect(throws: RunController.ReportError.unknownToken) { try rig.runs.report(token: "forged", task: t.id.uuidString, .comment("x")) }
        #expect(throws: RunController.ReportError.noSuchTask) { try rig.runs.report(token: token, task: other.id.uuidString, .comment("x")) }
        try rig.runs.report(token: token, task: "LUNA-1", .status(.waitingOnYou, reason: "QA gate: pick a height", phase: "qa"))
        var ticket = try #require(rig.store.task(t.id))
        #expect(rig.runs.state(of: ticket) == .waitingOnYou && ticket.runs.last?.waitingReason == "QA gate: pick a height" && ticket.runs.last?.phase == "qa")
        try rig.runs.report(token: token, task: t.id.uuidString, .check(1, done: true))
        #expect(rig.store.task(t.id)!.checklist.map(\.done) == [false, true])
        #expect(throws: RunController.ReportError.badValue("no subtask 5")) { try rig.runs.report(token: token, task: t.id.uuidString, .check(5, done: true)) }
        try rig.runs.report(token: token, task: t.id.uuidString, .status(.done, reason: nil, phase: nil))
        ticket = try #require(rig.store.task(t.id))
        #expect(!ticket.isDone, "a run's done is the machine's to act on, and this recipe waits for a merge")
        let read = try rig.runs.read(token: token, task: t.id.uuidString)
        #expect(read["id"] as? String == "LUNA-1" && read["title"] as? String == "T")
    }

    @Test func aReplyGoesToTheSessionThroughTheRecipe() async throws {
        let rig = make()
        let t = rig.store.addTask(title: "T", project: rig.project.id)
        _ = try await rig.runs.launch(t.id)
        rig.runs.reply(to: t.id, "Keep the buddy on the rail.", send: true)
        await eventually("steered") { !rig.fake.steered.isEmpty }
        // The run is mid-turn: the reply joins it rather than waiting for the next.
        #expect(rig.fake.steered.last?.0 == "Keep the buddy on the rail.")
        let c = try #require(rig.store.task(t.id)?.comments.last { $0.author == .you })
        #expect(c.kind == .answer)
        rig.runs.reply(to: t.id, "A note to self", send: false)
        await eventually("noted") { rig.store.task(t.id)?.comments.last?.kind == .note }
        #expect(rig.fake.sent.count == 1 && rig.fake.steered.count == 1 && rig.store.task(t.id)?.comments.last?.kind == .note,
                "comment only: nothing sent")
    }

    @Test func pastTheProjectsLimitAStartWaitsItsTurn() async throws {
        let rig = make()
        rig.store.editProject(rig.project.id) { $0.maxRuns = 1 }
        let a = rig.store.addTask(title: "A", column: BoardStage.plan.rawValue, project: rig.project.id)
        let b = rig.store.addTask(title: "B", column: BoardStage.plan.rawValue, project: rig.project.id)
        _ = try await rig.runs.launch(a.id)
        rig.store.letASessionWork(b.id); rig.runs.startHere(b.id)
        #expect(rig.runs.queued == [b.id] && rig.store.task(b.id)?.comments.last?.body.hasPrefix("Waiting for a free slot") == true)
    }

    @Test func aSessionCanBeSavedAsATicketInItsFoldersProject() async throws {
        let rig = make()
        let id = try await rig.sessions.open(kind: .codex, cwd: URL(fileURLWithPath: "/Users/me/Developer/luna-notch"), model: "gpt-6-luna", mode: "read-only")
        try await rig.sessions.send("Fix the flaky test\nin CI", to: id)
        let session = try #require(rig.sessions.sessions.first { $0.id == id })
        let t = rig.runs.saveAsTask(session: session)
        #expect(t.title == "Fix the flaky test" && t.projectId == rig.project.id && t.agent == .codex && t.runs.map(\.id) == [id])
        #expect(rig.runs.task(forSession: id)?.id == t.id)
    }

    // MARK: - The queue and Start

    /// The moment a transport's process is up: the test ends it, so Start stays opening until then.
    private final class Opening: @unchecked Sendable {
        private let lock = NSLock()
        private var isOver = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func wait() async {
            await withCheckedContinuation { c in
                let now = lock.withLock { () -> Bool in if !isOver { waiting.append(c) }; return isOver }
                if now { c.resume() }
            }
        }
        func end() {
            let all = lock.withLock { () -> [CheckedContinuation<Void, Never>] in isOver = true; defer { waiting = [] }; return waiting }
            all.forEach { $0.resume() }
        }
    }

    /// A transport whose process takes a moment to start: Start is still opening it.
    private final class SlowTransport: AgentTransport, @unchecked Sendable {
        let events: AsyncStream<AgentEvent>
        let feed: AsyncStream<AgentEvent>.Continuation
        private let opening: Opening
        init(opening: Opening) { self.opening = opening; (events, feed) = AsyncStream.makeStream(of: AgentEvent.self) }
        func start() async throws { await opening.wait() }
        func send(_ text: String) async throws {}
        func setModel(_ model: String?) async throws {}
        func setMode(_ mode: String) async throws {}
        func setEffort(_ effort: String?) async throws {}
        func interrupt() async {}
        func answer(_ approval: AgentApproval, decision: HookServer.Decision) async {}
        func stop() { feed.finish() }
    }

    private func makeSlow() -> (store: BoardStore, sessions: AgentSessionStore, runs: RunController, project: BoardProject, opening: Opening) {
        let store = BoardStore(folders: ProjectFolders(defaults: nil))
        let opening = Opening()
        let sessions = AgentSessionStore(makeTransport: { _, _, _, _, _ in SlowTransport(opening: opening) })
        let runs = RunController(store: { store }, sessions: sessions, catalog: HarnessCatalog(pluginsFile: URL(fileURLWithPath: "/nonexistent")),
                                 device: "mac-1")
        let project = store.addProject(named: "luna-notch", folder: URL(fileURLWithPath: "/Users/me/Developer/luna-notch"))
        return (store, sessions, runs, project, opening)
    }

    @Test func aQueuedTicketStartsWhenATurnEndsAndFreesTheSlot() async throws {
        let rig = make()
        rig.store.editProject(rig.project.id) { $0.maxRuns = 1 }
        let a = rig.store.addTask(title: "A", column: BoardStage.plan.rawValue, project: rig.project.id)
        let b = rig.store.addTask(title: "B", column: BoardStage.plan.rawValue, project: rig.project.id)
        _ = try await rig.runs.launch(a.id)
        rig.store.letASessionWork(b.id); rig.runs.startHere(b.id)
        #expect(rig.runs.queued == [b.id])
        rig.fake.feed.yield(.turnEnded(TurnSummary()))
        await eventually("B started") { rig.store.task(b.id)?.runs.count == 1 }
        #expect(rig.runs.queued.isEmpty && rig.store.task(b.id)?.runs.count == 1, "between A's turns its slot is B's")
    }

    @Test func closingARunsSessionFreesTheSlotForTheNextTicket() async throws {
        let rig = make()
        rig.store.editProject(rig.project.id) { $0.maxRuns = 1 }
        let a = rig.store.addTask(title: "A", column: BoardStage.plan.rawValue, project: rig.project.id)
        let b = rig.store.addTask(title: "B", column: BoardStage.plan.rawValue, project: rig.project.id)
        _ = try await rig.runs.launch(a.id)
        rig.store.letASessionWork(b.id); rig.runs.startHere(b.id)
        #expect(rig.runs.queued == [b.id])
        let session = try #require(rig.store.task(a.id)?.runs.last?.id)
        rig.sessions.close(session)
        await eventually("B started") { rig.store.task(b.id)?.runs.count == 1 }
        #expect(rig.runs.queued.isEmpty && rig.store.task(b.id)?.runs.count == 1, "A's session closed in Sessions: its slot is B's")
    }

    @Test func stopFreesTheSlotForTheNextTicket() async throws {
        let rig = make()
        rig.store.editProject(rig.project.id) { $0.maxRuns = 1 }
        let a = rig.store.addTask(title: "A", column: BoardStage.plan.rawValue, project: rig.project.id)
        let b = rig.store.addTask(title: "B", column: BoardStage.plan.rawValue, project: rig.project.id)
        _ = try await rig.runs.launch(a.id)
        rig.store.letASessionWork(b.id); rig.runs.startHere(b.id)
        rig.runs.stop(a.id)
        await eventually("B started") { rig.store.task(b.id)?.runs.count == 1 }
        #expect(rig.runs.queued.isEmpty && rig.store.task(b.id)?.runs.count == 1)
    }

    @Test func startNeverOpensASecondRunForALiveOne() async throws {
        let rig = make()
        let t = rig.store.addTask(title: "T", column: BoardStage.build.rawValue, project: rig.project.id)
        _ = try await rig.runs.launch(t.id)
        rig.store.letASessionWork(t.id); rig.runs.startHere(t.id)
        // The press leaves a comment; it was read, and no second run came with it.
        await eventually("pressed") { rig.store.task(t.id)?.comments.contains { $0.body.hasPrefix("You pressed Start") } == true }
        try await Task.sleep(for: .milliseconds(30))
        #expect(rig.store.task(t.id)?.runs.count == 1 && rig.sessions.sessions.count == 1)
    }

    @Test func aSecondPressWhileStartIsOpeningStartsNothing() async throws {
        let rig = makeSlow()
        let t = rig.store.addTask(title: "T", column: BoardStage.build.rawValue, project: rig.project.id)
        rig.store.letASessionWork(t.id); rig.runs.startHere(t.id)
        rig.store.letASessionWork(t.id); rig.runs.startHere(t.id)
        rig.opening.end()
        await eventually("opened") { rig.sessions.sessions.count == 1 && rig.store.task(t.id)?.runs.count == 1 }
        try await Task.sleep(for: .milliseconds(30))
        #expect(rig.sessions.sessions.count == 1 && rig.store.task(t.id)?.runs.count == 1)
    }

}
