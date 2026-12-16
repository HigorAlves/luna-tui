import Testing
import LunaDesign
import SwiftUI
import Foundation
import AppKit
import QuartzCore
import CoreTransferable
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// The board's views: the keyboard table, what a card shows, the sheet's
/// parsing, the sidebar's rows, the border band.
struct BoardViewTests {
    private func task(_ n: Int, _ column: String = BoardStage.intake.rawValue) -> BoardTask {
        BoardTask(number: n, title: "Task \(n)", columnId: column, order: Double(n))
    }

    @Test func theKeyboardTable() {
        #expect(BoardKeys.action(for: .character("c")) == .newTask)
        #expect(BoardKeys.action(for: .character("C")) == .newTask)
        #expect(BoardKeys.action(for: .character("n")) == .quickAdd)
        #expect(BoardKeys.action(for: .character("a")) == .advance)
        #expect(BoardKeys.action(for: .character("o")) == .openSession)
        #expect(BoardKeys.action(for: .character("p")) == .openPullRequest)
        #expect(BoardKeys.action(for: .character("x")) == .toggleDone)
        #expect(BoardKeys.action(for: .character("t")) == .moveToToday)
        #expect(BoardKeys.action(for: .character("f")) == .todayMode)
        #expect(BoardKeys.action(for: .character("i")) == .inboxMode)
        #expect(BoardKeys.action(for: .character("q")) == nil)
        #expect(BoardKeys.action(for: .character("c"), command: true) == nil, "⌘C stays copy")
        for n in 0...9 { #expect(BoardKeys.action(for: .character("\(n)"), command: true) == nil, "⌘\(n) moves nothing: the machine decides the moves") }
        #expect(BoardKeys.action(for: .character("3")) == .priority(.medium), "a digit alone sets priority")
        #expect(BoardKeys.action(for: .character("7")) == nil)
        #expect(BoardKeys.action(for: .space) == .open && BoardKeys.action(for: .return) == .open)
        #expect(BoardKeys.action(for: .return, command: true) == .openSheet)
        #expect(BoardKeys.action(for: .escape) == .close && BoardKeys.action(for: .delete) == .delete)
        #expect(BoardKeys.action(for: .delete, command: true) == nil)
        #expect(BoardKeys.action(for: .up) == .focusUp && BoardKeys.action(for: .down) == .focusDown)
        #expect(BoardKeys.action(for: .left) == .focusLeft && BoardKeys.action(for: .right) == .focusRight)
        #expect(BoardKeys.action(for: .right, command: true, shift: true) == nil && BoardKeys.action(for: .left, command: true, shift: true) == nil, "no key moves a card")
        #expect(BoardKeys.action(for: .right, command: true) == .focusRight, "⌘→ alone is not a move")
        #expect(BoardKeys.action(for: .character("/")) == .search, "/ finds a task")
        #expect(BoardKeys.legend.first?.keys == "/" && BoardKeys.legend.contains { $0.keys == "X" })
    }

    /// What the columns animate on: which cards sit where, and which
    /// columns are folded. A title or a run line changing is not a move.
    @Test func theLayoutKeyChangesWhenACardMovesNotWhenItIsRetitled() {
        var b = Board()
        b.tasks = [task(1, BoardStage.intake.rawValue), task(2, BoardStage.verify.rawValue)]
        let before = BoardView.layoutKey(BoardView.groups(board: b, filter: .init(), waiting: [], running: []))
        b.tasks[0].title = "Renamed"
        b.tasks[0].runs.append(BoardRun(id: UUID(), agentSessionId: nil, kind: .claudeCode, startedAt: Date()))
        #expect(BoardView.layoutKey(BoardView.groups(board: b, filter: .init(), waiting: [], running: [])) == before)
        b.tasks[0].columnId = BoardStage.verify.rawValue
        let moved = BoardView.layoutKey(BoardView.groups(board: b, filter: .init(), waiting: [], running: []))
        #expect(moved != before)
        b.collapsed.insert(.verify)
        #expect(BoardView.layoutKey(BoardView.groups(board: b, filter: .init(), waiting: [], running: [])) != moved, "a fold is a change of layout")
    }

    @Test func theBoardShowsEveryTaskByItsStatusWhateverItsDay() {
        var b = Board()
        var old = task(3, BoardStage.done.rawValue); old.completedAt = Date().addingTimeInterval(-10 * 86400)
        var fresh = task(4, BoardStage.done.rawValue); fresh.completedAt = Date(); fresh.labels = ["ui"]
        var planned = task(2, BoardStage.build.rawValue); planned.day = "2026-10-22"; planned.priority = .high
        var today = task(5, BoardStage.evidence.rawValue); today.day = "2026-10-21"
        b.tasks = [task(1, BoardStage.intake.rawValue), planned, old, fresh, today]
        let groups = BoardView.groups(board: b, filter: .init(), waiting: [], running: [])
        #expect(groups.map(\.id) == BoardStage.allCases.map(\.rawValue), "every stage shows")
        #expect(groups[3].tasks.map(\.number) == [2], "a task on a day is still on the board, by its status")
        #expect(groups[5].tasks.map(\.number) == [5])
        #expect(groups[7].tasks.map(\.number) == [4], "an old Done card is outside the window")

        b.view.doneWindow = .all
        #expect(BoardView.groups(board: b, filter: .init(), waiting: [], running: []).last?.tasks.count == 2)
        b.view.groupBy = .priority
        #expect(BoardView.groups(board: b, filter: .init(), waiting: [], running: []).first?.name == "Urgent")
        b.view.groupBy = .label
        let byLabel = BoardView.groups(board: b, filter: .init(), waiting: [], running: [])
        #expect(byLabel.map(\.name) == ["ui", "No label"] && byLabel[0].tasks.map(\.number) == [4])
        let p = BoardProject(name: "luna-notch")
        b.projects = [p]
        b.tasks[0].projectId = p.id
        b.view.groupBy = .project
        let byProject = BoardView.groups(board: b, filter: .init(), waiting: [], running: [])
        #expect(byProject.map(\.name) == ["luna-notch", "No project"] && byProject[0].tasks.map(\.number) == [1])
    }

    @Test func whatIsNotPlannedWaitsBesideTheDay() {
        let today = "2026-10-21"
        var b = Board()
        var planned = task(1, BoardStage.plan.rawValue); planned.day = today
        var done = task(2, BoardStage.plan.rawValue); done.completedAt = Date()
        b.tasks = [task(3, BoardStage.evidence.rawValue), planned, done, task(4, BoardStage.intake.rawValue)]
        #expect(TodayPlan.unplanned(b).map(\.number) == [4, 3], "not on a day, not done, in the stages' order")
    }

    @Test func theCardSaysWhatItsRunDoesAndWhatItOffers() {
        var t = task(14, BoardStage.plan.rawValue)
        #expect(BoardCardView.runLine(task: t, session: nil) == "", "a card without runs has no run row")
        t.runs = [BoardRun(id: UUID(), agentSessionId: nil, kind: .claudeCode, startedAt: Date(), harnessId: HarnessRecipe.claudeCodeId, state: .working)]
        var s = AgentSession(id: t.runs[0].id, kind: .claudeCode, cwd: URL(fileURLWithPath: "/w"))
        s.status = .working
        s.messages = [AgentMessage(role: .tool, text: "Edit · Foo.swift", tool: ToolRecord(id: "1", kind: .edit, label: "Edit · Foo.swift", detail: "/w/Foo.swift"))]
        #expect(BoardCardView.runLine(task: t, session: s) == "Claude Code · Edit · Foo.swift")
        s.status = .approval; s.pendingApproval = AgentApproval(id: "1", kind: .command, detail: "run xcodebuild", reason: nil)
        #expect(BoardCardView.runLine(task: t, session: s) == "Claude Code · wants to run xcodebuild")
        t.runs[0].waitingReason = "QA gate: pick a height"
        #expect(BoardCardView.runLine(task: t, session: s, state: .waitingOnYou) == "Claude Code · QA gate: pick a height", "waiting says why")
        t.runs[0].phase = "qa"; t.runs[0].phaseIndex = 6; t.runs[0].totalPhases = 9
        s.status = .working
        #expect(BoardCardView.runLine(task: t, session: s, state: .working).hasSuffix("· 6/9"), "the phase is its count; the bar draws it")
        #expect(BoardCardView.actions(task: t, session: nil) == ["start"])
        #expect(BoardCardView.actions(task: t, session: nil, canStart: false) == [], "no folder: no Start")
        #expect(BoardCardView.actions(task: t, session: s) == ["session"])
        t.pullRequest = BoardPullRequest(number: 1, url: URL(string: "https://g/p/1")!, state: .open, checks: .none, additions: 0, deletions: 0)
        #expect(BoardCardView.actions(task: t, session: nil) == ["start", "pr"])
        #expect(!BoardCardView.revealsOnHover(.intake), "Intake's cards keep their Start and don't change on hover")
        #expect(BoardCardView.revealsOnHover(.triage) && BoardCardView.revealsOnHover(.build))
        #expect(LiveBand.colors == (BotState.working.hex, BotState.thinking.hex))
    }

    @Test func theCardsLineAndTheHeaderSayWhatTheStudyDoes() {
        var b = Board()
        let p = BoardProject(name: "luna-notch"); b.projects = [p]
        var t = task(48); t.projectId = p.id; t.columnId = BoardStage.triage.rawValue
        #expect(BoardCardView.nowLine(task: t, session: nil, state: nil) == nil, "nothing to approve")
        t.machine = BoardMachineFacts(ticketId: "t", state: "awaiting_approval", words: "waits", actions: [.init(id: "approve", allowed: true)])
        t.machine = nil
        t.columnId = BoardStage.plan.rawValue
        t.columnId = BoardStage.verify.rawValue
        t.pullRequest = BoardPullRequest(number: 28, url: URL(string: "https://g/p/28")!, state: .open, checks: .running, additions: 0, deletions: 0)
        #expect(BoardCardView.nowLine(task: t, session: nil, state: nil) == "PR #28 · CI running")
        #expect(BoardView.summary(open: 13, waiting: 2, running: 2) == "13 open · 2 waiting on you · 2 agents working")
        #expect(BoardView.summary(open: 3, waiting: 0, running: 1) == "3 open · 1 agent working")
        #expect(BoardView.title(filter: .init(), board: b) == "Everything")
        #expect(BoardView.title(filter: .init(project: p.id), board: b) == "luna-notch")
        #expect(BoardPriority.urgent.symbol.name == "exclamationmark.square.fill" && BoardPriority.medium.symbol.value == 2.0 / 3)
        #expect(BoardColumnView<EmptyView>.width == 150 && BoardColumnView<EmptyView>.railWidth == 34)
        #expect(BoardView.columnWidth(available: 1174, open: 7, rails: 1) == 150, "the study's window: seven open stages at 150")
        #expect(BoardView.columnWidth(available: 1900, open: 7, rails: 1) == 254, "a wider screen: the columns take the room")
        #expect(BoardView.columnWidth(available: 900, open: 7, rails: 1) == 150, "a narrow one: never under 150, the board scrolls")
        #expect(BoardView.columnWidth(available: 1900, open: 8, rails: 0) == 226, "Done unfolded shares too")
    }

    @Test func theTaskSaysEachFieldAsTheStudyDoes() {
        #expect(TaskWords.estimateLine(estimate: 180, actualSeconds: 70 * 60) == "3h · 1h 10m spent")
        #expect(TaskWords.estimateLine(estimate: nil, actualSeconds: 30) == nil)
        #expect(TaskWords.plannedLine(day: "2026-10-31", start: 600, estimate: 90, today: "2026-10-31") == "Today 10:00")
        #expect(TaskWords.plannedLine(day: "2026-10-31", start: 600, estimate: 90, today: "2026-10-31", range: true) == "Today 10:00 – 11:30")
        #expect(TaskWords.plannedLine(day: "2026-11-01", start: nil, estimate: nil, today: "2026-10-31") == "Tomorrow")
        #expect(TaskWords.count([BoardCheck(text: "a", done: true), BoardCheck(text: "b")]) == "1 of 2")
        let ids = [UUID(), UUID(), UUID()]
        #expect(TaskWords.position(of: ids[1], in: ids) == "2 of 3")
        #expect(BoardTaskPage.neighbour(of: ids[0], in: ids, step: -1) == nil && BoardTaskPage.neighbour(of: ids[0], in: ids, step: 1) == ids[1])
        #expect(BoardTaskPage.copyText(id: "LUNA-45", title: "Hook state hardening") == "LUNA-45 Hook state hardening")
    }

    @Test func triagesPriorityOrdersACardWhenNoneIsSet() {
        var triaged = task(1); triaged.machine = BoardMachineFacts(ticketId: "t", state: "implementing", words: "building"); triaged.machine?.triagePriority = "P0"
        var low = task(2); low.priority = .low
        var manual = task(3); manual.priority = .high; manual.machine = triaged.machine
        #expect(triaged.effectivePriority == .urgent && manual.effectivePriority == .high)
        #expect(BoardLogic.sorted([low, manual, triaged], by: .priorityFirst).map(\.number) == [1, 3, 2])
        #expect(BoardLogic.sorted([low, manual, triaged], by: .priority).map(\.number) == [1, 3, 2])
    }

    @Test func priorityLeadsAsTheStudyOrdersIt() {
        #expect(TaskWords.priorityOrder == [.urgent, .high, .medium, .low, .none], "Urgent first, none last")
        #expect(TaskWords.priorityRows().map(\.key) == [1, 2, 3, 4, 0])
        #expect(TaskWords.priorityRows().first?.symbol == "exclamationmark.square.fill" && TaskWords.priorityRows()[1].bars == 1)
        #expect(BoardKeys.action(for: .character("1")) == .priority(.urgent) && BoardKeys.action(for: .character("0")) == .priority(.none))
        var a = task(1); a.priority = .low; a.order = 1
        var b = task(2); b.priority = .urgent; b.order = 3
        var c = task(3); c.priority = .urgent; c.order = 2
        #expect(BoardLogic.sorted([a, b, c], by: .priorityFirst).map(\.number) == [3, 2, 1], "priority first, then your order inside a level")
        #expect(BoardViewOptions().order == .priorityFirst && BoardViewOptions.Order.manual.takesDrops && BoardViewOptions.Order.priorityFirst.takesDrops)
    }

    @Test func theTimeChipReadsTheTimeboxOrTheEstimate() {
        var t = task(1)
        #expect(BoardCardView.timeChip(t) == nil)
        t.estimateMinutes = 45
        #expect(BoardCardView.timeChip(t) == "45m")
        t.startMinute = 14 * 60
        #expect(BoardCardView.timeChip(t) == "14:00 · 45m")
    }

    /// A card is dragged as its id in an item provider; the column's drop reads it back as a String.
    @Test func aDraggedCardIdArrivesAtTheDrop() async throws {
        let provider = NSItemProvider(object: "6BA7B810-9DAD-11D1-80B4-00C04FD430C8" as NSString)
        let text: String = try await withCheckedThrowingContinuation { c in
            _ = provider.loadTransferable(type: String.self) { c.resume(with: $0) }
        }
        #expect(UUID(uuidString: text) != nil)
    }

    @Test func theSheetParsesLabelsAndChecks() {
        #expect(NewTaskSheet.labels(from: " ui, Composer ,ui,, agents") == ["ui", "composer", "agents"])
        #expect(NewTaskSheet.labels(from: "") == [])
        #expect(NewTaskSheet.checklist(from: "row comes back\n- composer works\n\n  ") == ["row comes back", "composer works"])
        #expect(!NewTaskSheet.canCreate(NewTaskDraft(title: "  ")) && NewTaskSheet.canCreate(NewTaskDraft(title: "x")))
        let d = NewTaskDraft()
        #expect(d.agent == .claudeCode && !d.createMore && d.project == nil && d.acceptance.isEmpty && d.subtasks.isEmpty)
    }

    @Test func theTitlesTokensFillTheChipsAndLeaveTheTitleOnCreate() {
        var b = Board()
        let p = BoardProject(name: "luna-notch"); b.projects = [p]
        let now = Date(timeIntervalSince1970: 1_793_000_000)
        var d = NewTaskDraft(title: "Notch keeps asking #hooks @luna-notch =3h !1")
        d = NewTaskSheet.reading(d, board: b, now: now)
        #expect(d.labels == "hooks" && d.project == p.id && d.estimate == 180 && d.priority == .urgent)
        #expect(NewTaskSheet.keptTitle(d, board: b) == "Notch keeps asking", "the tokens leave the title")
        var plain = NewTaskDraft(title: "Buy milk"); plain.priority = .low
        #expect(NewTaskSheet.reading(plain, board: b, now: now) == plain, "no token: nothing changes")
        #expect(NewTaskSheet.keptTitle(plain, board: b) == "Buy milk")
        let rows = NewTaskSheet.dayRows(today: "2026-11-01")
        #expect(rows.map(\.title).prefix(3) == ["Not planned", "Today", "Tomorrow"] && rows.count == 8)
        let due = TaskWords.dueRows(today: "2026-11-01")
        #expect(due.map(\.title).prefix(3) == ["No due date", "Today", "Tomorrow"] && due.count == 8, "Due picks like Planned")
        let end = try! #require(TaskWords.dueDate(day: "2026-11-02"))
        #expect(BoardLogic.dayKey(end) == "2026-11-02" && Calendar.current.component(.hour, from: end) == 23, "due at the day's end")
        #expect(TaskWords.dueRow(end) == "2026-11-02" && TaskWords.dueRow(nil) == "none")
    }

    @Test func theSidebarsViewsAndProjectLines() {
        #expect(BoardSidebar.subline(open: 4, running: 1, waiting: 1, hasFolder: true) == "4 open · 1 running · 1 waiting")
        #expect(BoardSidebar.subline(open: 2, running: 0, waiting: 0, hasFolder: false) == "2 open · no folder")
        #expect(BoardSidebar.savedView(BoardLogic.Filter()) == .everything)
        #expect(BoardSidebar.savedView(BoardSidebar.filter(for: .running)) == .running)
        var byHand = BoardLogic.Filter(); byHand.runs = [.running]
        #expect(BoardSidebar.savedView(byHand) == nil, "tokens set by hand are not the view")
        #expect(BoardSidebar.SavedView.allCases.map(\.label) + [Inbox.legacyView] == BoardSavedView.reserved,
                "a saved view never takes a built-in's name, nor the old Waiting on you's")
        #expect(BoardSidebar.filter(for: .running).runs == [.running] && BoardSidebar.filter(for: .running).view == "Agents working")
        #expect(BoardSidebar.filter(for: .everything, query: "x") == BoardLogic.Filter(query: "x"))
        #expect(BoardSidebar.savedView(BoardLogic.Filter(project: UUID())) == nil, "a project picked is not a saved view")
        #expect(!BoardSidebar.SavedView.allCases.map(\.label).contains("Waiting on you"), "Waiting on you is the Inbox now")
        #expect(BoardSidebar.movedLine == "“Waiting on you” moved: it is the Inbox now.")
        #expect(BoardSidebar.viewExists("Waiting on you", in: Board()), "a filter naming it is not cleared as a deleted view: it opens the Inbox")
    }

    @Test func theRailPlacesBlocksSideBySideWhenTheyOverlap() {
        #expect(TimeboxRail.minute(atY: 0, dayStart: 480, snap: 15) == 480)
        #expect(TimeboxRail.minute(atY: TimeboxRail.hourHeight * 1.6, dayStart: 480, snap: 15) == 480 + 90, "96 minutes down snaps back to 90")
        #expect(TimeboxRail.y(ofMinute: 540, dayStart: 480) == TimeboxRail.hourHeight)
        let lanes = TimeboxRail.lanes([("a", 600, 660), ("b", 630, 690), ("c", 700, 730)])
        #expect(lanes["a"]! == (0, 2) && lanes["b"]! == (1, 2), "two overlapping share the width")
        #expect(lanes["c"]! == (0, 1), "one alone has it all")
    }

    @Test func aTasksTimeAndInsetAreWordedOnce() {
        var t = BoardTask(number: 1, title: "T", columnId: BoardStage.plan.rawValue, order: 1)
        t.actualSeconds = 102 * 60; t.estimateMinutes = 90
        #expect(TaskWords.actualLine(t) == "1h 42m of 1h 30m")
        #expect(CommentRow.kindWord(.summary) == "where it stands")
        #expect(TaskWords.inset >= 16, "the pane's content keeps a margin from its edges")
    }

    /// The band is Core Animation's: a gradient under a ring mask, turning once every 3 s; still under Reduce Motion.
    @Test @MainActor func theBorderBandTurnsInTheWindowServer() throws {
        let view = LoopLayerView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        view.loop = .orbit(.systemBlue, .systemPurple, corner: 8, width: 1.5)
        view.layout()
        let pattern = try #require(view.orbiting)
        #expect(pattern.type == .conic)
        #expect(pattern.bounds.width == hypot(200, 100), "wide enough to cover the card at any angle")
        let turn = try #require(pattern.animation(forKey: LoopLayerView.loopKey) as? CABasicAnimation)
        #expect(turn.keyPath == "transform.rotation.z" && turn.duration == Motion.Loop.orbit && turn.repeatCount == .infinity)
        let mask = try #require(pattern.superlayer?.mask as? CAShapeLayer)
        #expect(mask.fillRule == .evenOdd)
        let box = try #require(mask.path?.boundingBoxOfPath)
        #expect(abs(box.minX) < 0.01 && abs(box.minY) < 0.01 && abs(box.width - 200) < 0.01 && abs(box.height - 100) < 0.01,
                "the mask is the border ring at the card's edge, nothing inside: \(box)")
        #expect(view.movers.isEmpty && view.moving == nil)

        view.holdsStill = true
        #expect(view.orbiting?.animation(forKey: LoopLayerView.loopKey) == nil, "Reduce Motion: the band is drawn, not turned")
        view.loop = .spin(.white)
        #expect(view.orbiting == nil)
    }

    // MARK: - Review fixes

    @Test func controlAndOptionAreNotBoardKeysAndTodayIgnoresTheGrid() {
        #expect(BoardKeys.action(for: .character("x"), control: true) == nil && BoardKeys.action(for: .character("a"), option: true) == nil)
        #expect(BoardKeys.action(for: .left, command: true, shift: true, option: true) == nil)
        for a: BoardKeys.Action in [.focusUp, .focusLeft, .advance, .toggleDone, .delete, .priority(.high), .quickAdd, .open] {
            #expect(!BoardKeys.worksInToday(a), "\(a) would act on cards Today hides")
        }
        for a: BoardKeys.Action in [.newTask, .todayMode, .search, .close] { #expect(BoardKeys.worksInToday(a)) }
        #expect(!BoardKeys.legend.contains { $0.keys.contains("⌘") } && BoardKeys.legend.contains { $0.keys == "A" }, "every listed key is one the machine lets act")
    }

    @Test func keysAndTheBulkBarActOnTheSelectionFirst() {
        let a = UUID(), b = UUID(), c = UUID()
        #expect(Set(BoardView.acting(selection: [a, b], focused: c)) == [a, b])
        #expect(BoardView.acting(selection: [], focused: c) == [c] && BoardView.acting(selection: [], focused: nil).isEmpty)
        let shown = BoardView.Group(id: "intake", stage: nil, name: "Intake", symbol: "tray", tasks: [task(1)])
        #expect(BoardView.pruned([shown.tasks[0].id, a], shown: [shown]) == [shown.tasks[0].id], "a card no longer shown leaves the selection")
    }

    @Test func theBulkBarOffersOnlyWhereItsCardsCanGo() {
        var b = Board()
        var draft = task(1, BoardStage.intake.rawValue), running = task(2, BoardStage.build.rawValue)
        draft.machine = BoardMachineFacts(ticketId: "a", state: "draft", words: "draft", moves: [.init(to: .triage, allowed: true), .init(to: .done, allowed: true, confirm: "x"),
                                                                                              .init(to: .build, allowed: false, reason: "Moves happen in Intake only.")])
        running.machine = BoardMachineFacts(ticketId: "b", state: "implementing", words: "building", moves: [.init(to: .done, allowed: false, reason: "A stage is running.")])
        b.machine = BoardMachineState()
        b.tasks = [draft, running]
        #expect(BoardView.bulkTargets([draft.id], board: b) == [.triage, .done], "only where a move says allowed")
        #expect(BoardView.bulkTargets([running.id], board: b).isEmpty)
        #expect(BoardView.bulkTargets([draft.id, running.id], board: b) == [.triage, .done])
    }

    /// Plan my day's one Undo takes back the focus blocks Keep added too,
    /// and is offered when only blocks were kept.
    @Test func planMyDaysUndoTakesBackItsFocusBlocks() {
        var b = Board()
        var t = task(4); t.day = "2026-11-01"; t.startMinute = nil
        b.tasks = [t]
        let mine = BoardFocusBlock(day: "2026-11-02", startMinute: 600, minutes: 30)
        let other = BoardFocusBlock(day: "2026-11-02", startMinute: 900, minutes: 30)
        b.focusBlocks = [other, mine]
        let undo = BoardView.PlanUndo(tasks: [t.id: .init(day: "2026-11-01", start: nil, estimate: nil, labels: [])], focusBlocks: [mine.id])
        b.tasks[0].day = "2026-11-02"; b.tasks[0].startMinute = 540
        BoardView.undoPlan(undo, in: &b)
        #expect(b.tasks[0].day == "2026-11-01" && b.tasks[0].startMinute == nil)
        #expect(b.focusBlocks.map(\.id) == [other.id], "only the blocks this plan kept")
        #expect(BoardView.PlanUndo(tasks: [:], focusBlocks: [mine.id]).isEmpty == false)
        #expect(BoardView.PlanUndo(tasks: [:], focusBlocks: []).isEmpty)
        #expect(BoardView.planLine(tasks: 2, blocks: 0) == "Planned 2 tasks")
        #expect(BoardView.planLine(tasks: 0, blocks: 1) == "Planned 1 focus block")
        #expect(BoardView.planLine(tasks: 1, blocks: 2) == "Planned 1 task and 2 focus blocks")
    }

    @Test func quickAddsSheetKeepsEveryToken() {
        var b = Board()
        let p = BoardProject(name: "site")
        b.projects = [p]
        let d = BoardView.quickDraft("Ship the page tomorrow at 10am @site =45m !high #web", board: b, project: nil, day: nil)
        #expect(d.title == "Ship the page" && d.project == p.id && d.estimate == 45 && d.priority == .high && d.labels == "web")
        #expect(d.day != nil && d.startMinute == 600, "the day and the time come too")
        #expect(BoardView.quickDraft("Plain", board: b, project: p.id, day: "2026-10-21").day == "2026-10-21")
    }

    @Test func aDropOnACardMovesItEvenWhenTheOrderIsNotYours() {
        let id = UUID()
        #expect(BoardColumnView<EmptyView>.before(id, canReorder: true) == id)
        #expect(BoardColumnView<EmptyView>.before(id, canReorder: false) == nil, "into the column, its order the view's")
    }

    @Test func theStagePickerListsOnlyWhereTheTicketCanGo() {
        let rows = TaskWords.stageRows(current: .build, reachable: [.intake, .triage, .build, .verify, .evidence, .done])
        #expect(rows.map(\.id) == ["intake", "triage", "build", "verify", "evidence", "done"])
        #expect(TaskWords.stageRows(current: .build).count == 8)
    }

    @Test func theListIsTheWindowsOwnRowsAndTheInspectorIsFreshPerTicket() throws {
        let root = LunaSources.appRoot.path
        let board = try String(contentsOfFile: LunaSources.path("BoardView.swift"), encoding: .utf8)
        #expect(!board.contains("List(selection:"), "a stock List goes grey when the window is not key")
        let inspector = try String(contentsOfFile: LunaSources.path("BoardTaskInspector.swift"), encoding: .utf8)
        #expect(inspector.contains(".id(taskId)"), "another ticket's composer draft never shows on this one")
    }
}
