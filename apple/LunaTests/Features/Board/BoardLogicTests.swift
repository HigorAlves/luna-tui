import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// What a card says, where a move lands, what a drag will trigger.
struct BoardLogicTests {
    private let today = "2026-10-21"
    private let project = BoardProject(name: "luna-notch")
    private func board(_ tasks: [BoardTask]) -> Board {
        var b = Board()
        b.projects = [project]
        b.tasks = tasks
        return b
    }
    private func task(_ n: Int, _ column: String = BoardStage.intake.rawValue, order: Double? = nil) -> BoardTask {
        BoardTask(number: n, title: "Task \(n)", columnId: column, order: order ?? Double(n))
    }

    @Test func columnsKeepTheirOrderAndNewCardsLandLast() {
        let b = board([task(2, order: 5), task(1, order: 1), task(3, BoardStage.done.rawValue, order: 0)])
        #expect(BoardLogic.tasks(in: .intake, of: b).map(\.number) == [1, 2])
        #expect(BoardLogic.nextOrder(in: .intake, of: b) == 6)
        #expect(BoardLogic.nextOrder(in: .verify, of: b) == 1)
    }

    @Test func theBriefIsTheFirstPrompt() {
        var t = task(1)
        t.title = "Resume sessions after a restart"
        #expect(BoardLogic.briefPrompt(for: t) == "Resume sessions after a restart")
        t.brief = "  Use --resume on the id.  "
        t.checklist = [BoardCheck(text: "row comes back"), BoardCheck(text: "composer works", done: true)]
        #expect(BoardLogic.briefPrompt(for: t) == "Resume sessions after a restart\n\nUse --resume on the id.\n\nAcceptance:\n- [ ] row comes back\n- [x] composer works")
    }

    @Test func theBriefNamesTheKindSoTheAgentKnowsHowToWork() {
        var t = task(1)
        t.title = "Island freezes after sleep"
        t.kind = .bug
        t.brief = "Open the lid, the ring stays grey."
        let prompt = BoardLogic.briefPrompt(for: t)
        #expect(prompt.hasPrefix("Island freezes after sleep\n\nType: Bug. "), "the kind follows the title, before the brief")
        #expect(prompt.contains(BoardTaskKind.bug.guidance!))
        #expect(prompt.hasSuffix("Open the lid, the ring stays grey."))
        t.kind = .task
        #expect(!BoardLogic.briefPrompt(for: t).contains("Type:"), "a plain task reads as before")
    }

    @Test func theRunLineFollowsTheSession() {
        let now = Date(timeIntervalSince1970: 10_000)
        #expect(BoardLogic.runLine(kind: .claudeCode, status: nil, lastStep: nil, approval: nil, idleSince: nil) == "Claude Code · not started")
        #expect(BoardLogic.runLine(kind: .claudeCode, status: .working, lastStep: "Editing AgentComposer.swift", approval: nil, idleSince: nil) == "Claude Code · Editing AgentComposer.swift")
        #expect(BoardLogic.runLine(kind: .claudeCode, status: .working, lastStep: nil, approval: nil, idleSince: nil) == "Claude Code · working")
        #expect(BoardLogic.runLine(kind: .claudeCode, status: .approval, lastStep: nil, approval: "run xcodebuild", idleSince: nil) == "Claude Code · wants to run xcodebuild")
        #expect(BoardLogic.runLine(kind: .codex, status: .question, lastStep: nil, approval: nil, idleSince: nil) == "Codex · has a question")
        #expect(BoardLogic.runLine(kind: .codex, status: .idle, lastStep: nil, approval: nil, idleSince: now.addingTimeInterval(-240), now: now) == "Codex · turn ended 4 min ago")
        #expect(BoardLogic.runLine(kind: .codex, status: .failed("x"), lastStep: nil, approval: nil, idleSince: nil) == "Codex · failed")
        #expect(BoardLogic.runLine(kind: .claudeCode, status: .idle, lastStep: nil, approval: nil, idleSince: now, reply: "**Got it**, test tag received.\nMore", now: now)
                == "Claude Code · Got it, test tag received.", "after the turn, the reply's first line")
        #expect(BoardLogic.firstLine("\n## Heading\n- item") == "Heading")
        #expect(BoardLogic.firstLine(String(repeating: "x", count: 100))?.count == 80)
        #expect(BoardLogic.firstLine("   ") == nil && BoardLogic.firstLine(nil) == nil)
        #expect(BoardLogic.ago(now.addingTimeInterval(-30), now: now) == "just now")
        #expect(BoardLogic.ago(now.addingTimeInterval(-7200), now: now) == "2 h ago")
        #expect(BoardLogic.ago(now.addingTimeInterval(-3 * 86400), now: now) == "3 d ago")
    }

    @Test func onlyAWorkingAgentTurnsTheBorder() {
        #expect(BoardLogic.bandTurns(.working) && BoardLogic.bandTurns(.starting))
        for s in [AgentStatus.idle, .approval, .question, .ended, .failed("x")] { #expect(!BoardLogic.bandTurns(s)) }
        #expect(!BoardLogic.bandTurns(nil))
    }

    @Test func thePRChipReadsTheState() {
        let url = URL(string: "https://g/p/10")!
        let open = BoardLogic.prChip(BoardPullRequest(number: 10, url: url, state: .open, checks: .passing, additions: 412, deletions: 36))
        #expect(open.text == "#10 · +412 −36" && open.tone == .good && open.symbol == "checkmark.circle.fill")
        #expect(BoardLogic.prChip(BoardPullRequest(number: 9, url: url, state: .draft, checks: .none, additions: 0, deletions: 0)).text == "#9 · draft")
        let failing = BoardLogic.prChip(BoardPullRequest(number: 8, url: url, state: .open, checks: .failing, additions: 1, deletions: 1))
        #expect(failing.text == "#8 · checks failed" && failing.tone == .bad)
        #expect(BoardLogic.prChip(BoardPullRequest(number: 8, url: url, state: .open, checks: .running, additions: 1, deletions: 1)).text == "#8 · checks running")
        #expect(BoardLogic.prChip(BoardPullRequest(number: 8, url: url, state: .open, checks: .none, additions: 0, deletions: 0)).text == "#8")
        #expect(BoardLogic.prChip(BoardPullRequest(number: 7, url: url, state: .merged, checks: .passing, additions: 1, deletions: 1)).text == "#7 · merged")
        #expect(BoardLogic.prChip(BoardPullRequest(number: 6, url: url, state: .closed, checks: .none, additions: 0, deletions: 0)).tone == .neutral)
    }

    @Test func doneFadesAfterTheWindow() {
        let now = Date()
        var fresh = task(1, BoardStage.done.rawValue); fresh.completedAt = now.addingTimeInterval(-86400)
        var old = task(2, BoardStage.done.rawValue); old.completedAt = now.addingTimeInterval(-8 * 86400)
        #expect(BoardLogic.showsInDone(fresh, window: .week, now: now) && !BoardLogic.showsInDone(old, window: .week, now: now))
        #expect(BoardLogic.showsInDone(old, window: .all, now: now) && !BoardLogic.showsInDone(fresh, window: .none, now: now))
    }

    @Test func filtersMatchTitleIdLabelsNotesAndSubtasksAndSayWhatTheyHid() {
        var a = task(14); a.title = "Attachments as chips"; a.labels = ["composer"]; a.projectId = project.id
        var b = task(13); b.title = "Slash palette"; b.agent = .codex; b.priority = .high; b.projectId = project.id
        var c = task(12); c.title = "Effort chip"; c.runs = [BoardRun(id: UUID(), agentSessionId: nil, kind: .claudeCode, startedAt: Date())]
        c.brief = "Read the gauge"; c.checklist = [BoardCheck(text: "high and max")]
        let all = [a, b, c]
        let board = board(all)
        #expect(BoardLogic.filtered(all, board: board, filter: .init(query: "gauge")).map(\.number) == [12], "notes")
        #expect(BoardLogic.filtered(all, board: board, filter: .init(query: "max")).map(\.number) == [12], "subtasks")
        #expect(BoardLogic.filtered(all, board: board, filter: .init(project: project.id)).map(\.number) == [14, 13])
        #expect(BoardLogic.filtered(all, board: board, filter: .init(query: "chip")).map(\.number) == [14, 12])
        #expect(BoardLogic.filtered(all, board: board, filter: .init(query: "luna-13")).map(\.number) == [13])
        #expect(BoardLogic.filtered(all, board: board, filter: .init(query: "compos")).map(\.number) == [14])
        #expect(BoardLogic.filtered(all, board: board, filter: { var f = BoardLogic.Filter(); f.agents = [.codex]; return f }()).map(\.number) == [13])
        #expect(BoardLogic.filtered(all, board: board, filter: { var f = BoardLogic.Filter(); f.priorities = [.high]; return f }()).map(\.number) == [13])
        #expect(BoardLogic.filtered(all, board: board, filter: { var f = BoardLogic.Filter(); f.kinds = [.bug]; return f }()).isEmpty)
        var bug = all[0]; bug.kind = .bug
        #expect(BoardLogic.filtered([bug] + all.dropFirst(), board: board, filter: { var f = BoardLogic.Filter(); f.kinds = [.bug]; return f }()).map(\.number) == [bug.number])
        #expect(BoardLogic.filtered(all, board: board, filter: { var f = BoardLogic.Filter(); f.labels = ["composer"]; return f }()).map(\.number) == [14])
        #expect(BoardLogic.filtered(all, board: board, filter: { var f = BoardLogic.Filter(); f.runs = [.hasRun]; return f }()).map(\.number) == [12])
        #expect(BoardLogic.filtered(all, board: board, filter: { var f = BoardLogic.Filter(); f.runs = [.waiting]; return f }(), waiting: [b.id]).map(\.number) == [13])
        #expect(BoardLogic.filtered(all, board: board, filter: { var f = BoardLogic.Filter(); f.runs = [.running]; return f }(), running: [a.id, c.id]).map(\.number) == [14, 12])
        #expect(BoardLogic.filtered(all, board: board, filter: .init()).count == 3)
        #expect(BoardLogic.Filter().isEmpty && !BoardLogic.Filter(query: "x").isEmpty)
        #expect(BoardLogic.hiddenLine(total: 3, shown: 1) == "2 hidden by filters")
        #expect(BoardLogic.hiddenLine(total: 3, shown: 3) == nil)
    }

    @Test func theOrderOptionsSort() {
        var a = task(1); a.priority = .low; a.updatedAt = Date(timeIntervalSince1970: 1); a.createdAt = Date(timeIntervalSince1970: 3)
        var b = task(2); b.priority = .urgent; b.updatedAt = Date(timeIntervalSince1970: 3); b.createdAt = Date(timeIntervalSince1970: 1)
        var c = task(3, order: 0.5); c.priority = .urgent; c.updatedAt = Date(timeIntervalSince1970: 2); c.createdAt = Date(timeIntervalSince1970: 2)
        let all = [a, b, c]
        #expect(BoardLogic.sorted(all, by: .manual).map(\.number) == [3, 1, 2])
        #expect(BoardLogic.sorted(all, by: .updated).map(\.number) == [2, 3, 1])
        #expect(BoardLogic.sorted(all, by: .priority).map(\.number) == [2, 3, 1], "urgent first, then by number")
        #expect(BoardLogic.sorted(all, by: .created).map(\.number) == [1, 3, 2])
    }

    private func facts(_ moves: [BoardMachineFacts.Move] = [], actions: [BoardMachineFacts.Action] = []) -> BoardMachineFacts {
        var f = BoardMachineFacts(ticketId: "t", state: "draft", words: "draft")
        f.moves = moves; f.actions = actions
        return f
    }

    /// A drop is legal only where one of the machine's `moves` says allowed: today a draft's Triage (start) and Done (cancel, after a yes).
    @Test func aDropIsLegalOnlyWhereTheMachinesMovesSayAllowed() {
        var b = board([])
        b.machine = BoardMachineState()
        var t = task(1)
        t.machine = facts([.init(to: .triage, allowed: true), .init(to: .done, allowed: true, confirm: "This cancels the ticket: it is archived and stays in Done."),
                           .init(to: .build, allowed: false, reason: "Moves happen in Intake only. A stage is running.")])
        #expect(BoardLogic.moveRefusal(t, to: .triage, in: b) == nil && BoardLogic.moveRefusal(t, to: .intake, in: b) == nil, "where it is, nothing to say")
        #expect(BoardLogic.moveRefusal(t, to: .build, in: b) == "Moves happen in Intake only. A stage is running.")
        #expect(BoardLogic.moveRefusal(t, to: .ship, in: b) == "The Harness didn't say whether it may move there.")
        #expect(BoardLogic.reachable(t, in: b) == [.intake, .triage, .done])
        #expect(BoardLogic.dropLine(t, to: .triage, in: b) == "Intake → Triage")
        #expect(BoardLogic.dropLine(t, to: .done, in: b) == "Intake → Done · This cancels the ticket: it is archived and stays in Done.")
        b.machine = BoardMachineState(readOnly: "The Luna machine isn't running.")
        #expect(BoardLogic.moveRefusal(t, to: .triage, in: b) == "The Luna machine isn't running.")
        #expect(BoardLogic.moveRefusal(task(2), to: .triage, in: board([])) == "The Harness doesn't have this ticket yet.")
    }

    @Test func approveIsTheMachinesAction() {
        var t = task(1, BoardStage.plan.rawValue)
        #expect(!BoardLogic.canApprove(t) && !BoardLogic.readyForApproval(t))
        t.machine = facts(actions: [.init(id: "approve", allowed: true)])
        #expect(BoardLogic.canApprove(t) && BoardLogic.readyForApproval(t))
        t.machine = facts(actions: [.init(id: "approve", allowed: false, reason: "No gate is open.")])
        #expect(!BoardLogic.canApprove(t))
    }

    /// Your manual order of a stage is its list of ids (`board_order`): a drop puts the card before another, or last.
    @Test func aDropLandsBeforeItsNeighbourOrLast() {
        let a = UUID(), b = UUID(), c = UUID()
        #expect(BoardLogic.arranged([a, b, c], moving: c, before: a) == [c, a, b])
        #expect(BoardLogic.arranged([a, b, c], moving: a, before: nil) == [b, c, a], "no neighbour: at the end")
        #expect(BoardLogic.arranged([a, b, c], moving: b, before: b) == [a, b, c], "dropped on itself it stays")
        #expect(BoardLogic.arranged([a, b], moving: c, before: b) == [a, c, b], "a card the list doesn't hold yet is put in")
    }

    @Test func withPriorityFirstACardMovesInsideItsLevel() {
        var hi = task(1), lo = task(2), hi2 = task(3)
        hi.priority = .high; hi2.priority = .high; lo.priority = .low
        let ids = [hi.id, lo.id, hi2.id]
        #expect(BoardLogic.arranged(ids, moving: hi2.id, before: hi.id, among: [hi, lo, hi2]) == [hi2.id, hi.id, lo.id], "inside its level")
        #expect(BoardLogic.arranged(ids, moving: hi2.id, before: lo.id, among: [hi, lo, hi2]) == [hi.id, lo.id, hi2.id], "by a card of another level: the end of its own")
    }

    @Test func theGridIsWalkedAndWhatNeedsYouIsStepped() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        let grid = [[a, b], [], [c], [d]]
        #expect(BoardView.moved(grid, from: nil, down: 1) == a && BoardView.moved(grid, from: a, down: 1) == b && BoardView.moved(grid, from: b, down: 9) == b)
        #expect(BoardView.moved(grid, from: b, right: 1) == c && BoardView.moved(grid, from: c, right: -1) == a && BoardView.moved(grid, from: d, right: 1) == d)
        #expect(BoardView.stepped([a, c], from: a, 1) == c && BoardView.stepped([a, c], from: c, 1) == a && BoardView.stepped([a, c], from: nil, -1) == c && BoardView.stepped([], from: a, 1) == nil)
    }
}
