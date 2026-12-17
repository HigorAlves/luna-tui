import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders the board and its pieces to PNGs for a person to compare with
/// docs/design/plan/plan-page.html, light and dark. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild test -only-testing:LunaTests/BoardSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct BoardSnapshot {
    /// A Tuesday like the study's: a project with a folder, a ticket waiting, today's timeboxes.
    private func seed() -> BoardStore {
        let store = BoardStore.shared
        store.update { $0 = Board(); $0.machine = BoardMachineState() }
        let p = store.addProject(named: "luna-notch", folder: URL(fileURLWithPath: "/Users/me/Developer/luna-notch"))
        store.ensureLabels(["Deep work", "Release", "Review", "Personal"])
        store.editLabel("Release") { $0.hue = 1 }; store.editLabel("Review") { $0.hue = 2 }; store.editLabel("Personal") { $0.hue = 3; $0.excludedFromCapacity = true }
        let today = store.today
        store.addTask(title: "Clean up the feat/snapping-2 worktree", estimate: 15, labels: ["Deep work"])
        store.addTask(title: "Renew the Apple Developer membership", due: Date().addingTimeInterval(86400 * 2))
        store.addTask(title: "Look into importing Reminders", estimate: 60)
        let spec = store.addTask(title: "Write the Plan spec", column: BoardStage.build.rawValue, day: store.today, startMinute: 600, estimate: 90, labels: ["Deep work"],
                                 checklist: ["a", "b", "c", "d"])
        store.setDone(spec.id, true)
        store.addTask(title: "Release notes for beta.4", column: BoardStage.build.rawValue, day: store.today, startMinute: 14 * 60, estimate: 45, labels: ["Release"],
                      checklist: ["Collect the merged PR titles", "Strip links into the private repo", "Read it once on the changelog page"])
        store.addTask(title: "Review PR #25: DMG background", column: BoardStage.build.rawValue, day: store.today, startMinute: 15 * 60, estimate: 30, labels: ["Review"])
        let waiting = store.addTask(title: "Today tab layout", column: BoardStage.evidence.rawValue, project: p.id, day: store.today)
        store.edit(waiting.id) { t in
            t.runs = [BoardRun(id: UUID(), agentSessionId: "s", kind: .claudeCode, startedAt: Date(), harnessId: "plugin.orc", state: .waitingOnYou)]
            t.runs[0].waitingReason = "QA gate: pick a height"; t.runs[0].phase = "qa"; t.runs[0].phaseIndex = 6; t.runs[0].totalPhases = 9
            t.comments = [BoardComment(author: .luna, name: "Luna", body: "You pressed Start · orc flow", kind: .status),
                          BoardComment(author: .agent, name: "orc flow", body: "**Where it stands**\n- TodayTabView at read height\n- Suite green, 312 of 312\n\nNext: QA against island-redesign.html.", kind: .summary),
                          BoardComment(author: .you, body: "Keep the buddy on the rail, the study has it at 56.", kind: .answer)]
        }
        store.edit(waiting.id) { t in
            t.priority = .urgent; t.kind = .bug; t.estimateMinutes = 180; t.actualSeconds = 70 * 60; t.labels = ["hooks", "notch"]
            t.brief = "When the user answers a permission prompt in the terminal, the notch card stays until clicked. The held hook must let go as soon as the prompt is settled elsewhere."
            t.acceptance = [BoardCheck(text: "Terminal Yes closes the notch card", done: true), BoardCheck(text: "Terminal No closes it too", done: true),
                            BoardCheck(text: "Background tasks show as waiting", done: true), BoardCheck(text: "Stale cards are put away after the session ends")]
            t.checklist = [BoardCheck(text: "Trace PermissionRequest to PostToolUse", done: true), BoardCheck(text: "Release on SessionEnd"), BoardCheck(text: "Bump the mod to 0.5.0")]
            t.branch = "bug/PLAT-412"
            t.runs[0].waitingSince = Date().addingTimeInterval(-52 * 60)
            t.runs[0].spend = [BoardSpend(at: Date(), usd: 1.42)]
            t.activity = [BoardActivity(who: "You", what: "set priority to Urgent and started the run"), BoardActivity(who: "Luna", what: "moved it to Build")]
        }
        let long = store.addTask(title: "Hook state hardening", column: BoardStage.build.rawValue, project: p.id)
        store.edit(long.id) { t in
            t.priority = .urgent; t.stageSince = Date().addingTimeInterval(-200 * 60)
            var r = BoardRun(id: UUID(), agentSessionId: nil, kind: .claudeCode, startedAt: Date(), state: .stopped)
            r.spend = [BoardSpend(at: Date(), usd: 5.10)]
            t.runs = [r]
        }
        let accountant = store.addTask(title: "Answer the accountant", column: BoardStage.plan.rawValue, day: store.today, estimate: 20)
        store.edit(accountant.id) { $0.rolledCount = 1 }
        store.addTask(title: "Promote beta.4 to stable", column: BoardStage.plan.rawValue, day: BoardLogic.day(store.today, plus: 1), estimate: 30, due: Date().addingTimeInterval(86400), labels: ["Release"])
        store.addTask(title: "Capture view in the notch", column: BoardStage.plan.rawValue, project: p.id, day: BoardLogic.day(store.today, plus: 1))
        store.addTask(title: "Board ↔ Plan link", column: BoardStage.plan.rawValue, day: BoardLogic.day(store.today, plus: 3), estimate: 180, labels: ["Deep work"])
        _ = today
        return store
    }

    private func write(_ view: some View, _ name: String, width: CGFloat, height: CGFloat, dark: Bool) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        // A hosting view, not ImageRenderer: that one draws no scroll view and no menu.
        let host = NSHostingView(rootView: view.frame(width: width, height: height).environment(\.colorScheme, dark ? .dark : .light).lunaEnvironment())
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("board-\(name)-\(dark ? "dark" : "light").png"))
    }

    /// The study's Filters page: the bar under the band, the Filter and
    /// Display menus, Save as view, a sidebar view's token, no match.
    @Test func renderTheFilters() throws {
        let store = seed()
        let p = store.board.projects.first!.id
        var f = BoardLogic.Filter()
        f.projects = [p]; f.stages = [BoardStage.build.rawValue, BoardStage.evidence.rawValue]; f.runs = [.hasRun]
        store.saveView(named: "Hooks in flight", filter: f)
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            let window = HStack(spacing: 0) {
                BoardSidebar(filter: .constant(f), query: .constant(""))
                    .frame(width: 260).background(SidebarGround())
                BoardView(selectedTask: .constant(nil), filter: .constant(f), onOpenSession: { _ in }).background(SettingsTheme.page)
            }
            try write(window, "filtered", width: 1440, height: 640, dark: dark)
            var stage = f; stage.view = nil
            try write(BoardFilterMenu(filter: .constant(stage), board: store.board, start: .stage).background(WindowChrome.raised).background(SettingsTheme.page),
                      "filter-menu", width: 520, height: 400, dark: dark)
            try write(BoardDisplayMenu(view: .constant(store.board.view)).background(WindowChrome.raised).background(SettingsTheme.page), "display-menu", width: 340, height: 360, dark: dark)
            try write(SaveViewPopover(filter: f, board: store.board, onSave: { _ in }).background(WindowChrome.raised).background(SettingsTheme.page), "save-view", width: 300, height: 150, dark: dark)
            try write(BoardFilterBar(filter: .constant(BoardSidebar.filter(for: .running)), board: store.board).background(SettingsTheme.page),
                      "view-token", width: 900, height: 48, dark: dark)
            var none = BoardLogic.Filter(); none.labels = ["nothing"]
            try write(BoardView(selectedTask: .constant(nil), filter: .constant(none), onOpenSession: { _ in }).background(SettingsTheme.page),
                      "no-match", width: 1180, height: 420, dark: dark)
        }
    }

    /// The study's Rituals: Plan the day at Choose today, Shut down at What's left, in the window.
    @Test func renderRituals() throws {
        let store = seed()
        let nav = BoardNavigator.shared
        defer { nav.ritual = nil; nav.ritualStep = [:] }
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            for (r, step, name) in [(BoardNavigator.Ritual.planning, 1, "ritual-plan"), (.planning, 0, "ritual-review"), (.planning, 2, "ritual-fit"),
                                    (.shutdown, 1, "ritual-left"), (.shutdown, 0, "ritual-did")] {
                nav.ritual = r; nav.ritualStep = [r: step]
                try write(BoardView(selectedTask: .constant(nil), filter: .constant(.init()), onOpenSession: { _ in }).background(SettingsTheme.page),
                          name, width: 1180, height: 820, dark: dark)
            }
        }
        _ = store
    }

    /// The study's Today page: Not planned by stage, the week, the day's
    /// rows, the timeline with the calendar's events.
    @Test func renderToday() throws {
        let store = seed()
        let cal = Calendar.current
        let day = cal.startOfDay(for: Date())
        func at(_ h: Int, _ m: Int = 0) -> Date { cal.date(byAdding: .minute, value: h * 60 + m, to: day)! }
        let state = IslandState.shared
        let before = state.calendarEvents
        state.calendarEvents = [
            CalendarEventItem(id: "standup", title: "Standup", startDate: at(9, 30), endDate: at(9, 45), isAllDay: false, colorHex: "#3B82F6"),
            CalendarEventItem(id: "lunch", title: "Lunch", startDate: at(12), endDate: at(13), isAllDay: false, colorHex: "#22AA5A"),
            CalendarEventItem(id: "design", title: "1:1 with design", startDate: at(16), endDate: at(16, 30), isAllDay: false, colorHex: "#3B82F6"),
            CalendarEventItem(id: "beta", title: "Beta release window", startDate: day, endDate: at(24), isAllDay: true, colorHex: "#3B82F6"),
        ]
        defer { state.calendarEvents = before; BoardNavigator.shared.today = false }
        BoardNavigator.shared.today = true
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            try write(BoardView(selectedTask: .constant(nil), filter: .constant(.init()), onOpenSession: { _ in }).background(SettingsTheme.page),
                      "today", width: 1180, height: 900, dark: dark)
            let picked = store.board.tasks.first { $0.title == "Look into importing Reminders" }
            try write(TimeboxRail(board: store.board, day: store.today, events: state.calendarEvents, selected: nil,
                                  dragging: picked.map { ($0.title, $0.estimateMinutes) },
                                  previewMinute: 13 * 60 + 15, onSelect: { _ in }, onDropTask: { _, _ in }, onRetime: { _, _, _ in },
                                  onClear: { _ in }, onAddEventAsTask: { _ in }).background(SettingsTheme.page),
                      "today-drop", width: TimeboxRail.width, height: 900, dark: dark)
        }
    }

    @Test func renderTheBoardItsInspectorAndTheNotch() throws {
        let store = seed()
        let waiting = store.board.tasks.first { $0.title == "Today tab layout" }!.id
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            let window = HStack(spacing: 0) {
                VStack(spacing: 0) {
                    WindowModeSwitch(modes: AgentsView.modes(gitBadge: 0), selection: .constant(AgentsView.Mode.board))
                        .padding(.horizontal, 10).padding(.top, 38).padding(.bottom, 8)
                    BoardSidebar(filter: .constant(.init()), query: .constant(""))
                }
                .frame(width: 260).background(SidebarGround())
                BoardView(selectedTask: .constant(nil), filter: .constant(.init()), onOpenSession: { _ in }).background(SettingsTheme.page)
            }
            try write(window, "board", width: 1440, height: 900, dark: dark)
            let project = store.board.projects.first!.id
            var draft = NewTaskDraft(title: "Notch keeps asking after a terminal answer", project: project, labels: "hooks", estimate: 180,
                                     day: store.today, kind: .bug, priority: .urgent)
            draft.brief = "When the user answers a permission prompt in the terminal, the notch card stays until clicked."
            draft.acceptance = ["Terminal Yes closes the notch card", "Terminal No closes it too"]
            draft.subtasks = ["Trace PermissionRequest to PostToolUse"]
            try write(NewTaskSheet(board: store.board, draft: draft, onCreate: { _, _ in }), "new-task", width: 680, height: 760, dark: dark)
            let b = store.board
            let cards = VStack(spacing: 7) {
                ForEach(store.tasks(onDay: store.today)) { t in
                    BoardCardView(task: t, context: .init(t, in: b), view: b.view, session: nil, runState: RunController.shared.state(of: t), focused: false,
                                  canStart: t.projectId != nil, onToggleDone: {}, onStart: {}, onOpenSession: {}, onOpenPullRequest: {})
                }
            }
            .padding(10).background(SettingsTheme.tile, in: RoundedRectangle(cornerRadius: 10)).padding(14).background(SettingsTheme.page)
            try write(cards, "cards", width: 240, height: 620, dark: dark)
        }
        let state = IslandState.shared
        state.planNudge = PlanNudge(kind: .timebox, text: "Time for Review PR #25.", detail: "15:00 – 15:30 · Release notes is still open", taskId: UUID())
        defer { state.planNudge = nil }
        try write(TodayIslandView(state: state).padding(.top, 40).background(Color.black), "today-island", width: IslandConst.expandedWidth, height: 248, dark: true)
        IslandDrafts.shared.capture = "Send the proposal tomorrow at 10am #Release =45m"
        defer { IslandDrafts.shared.capture = "" }
        try write(CaptureIslandView(state: state).padding(.top, 30).background(Color.black), "capture-island", width: IslandConst.expandedWidth, height: 160, dark: true)
    }

    /// Focus on the day (docs/design/island/island-redesign.html, "Focus"): the
    /// timeline with focus done (hatched), a kept block and Plan my day's
    /// suggested one (dashed), in focus red beside the meetings and tasks.
    @Test func renderFocusOnTheDay() throws {
        let store = seed()
        let cal = Calendar.current
        let today = store.today
        store.update { $0.focusBlocks = [BoardFocusBlock(day: today, startMinute: 11 * 60, minutes: 30, taskId: $0.tasks.first?.id)] }
        let nine = cal.date(bySettingHour: 9, minute: 30, second: 0, of: Date())!
        let events = [CalendarEventItem(id: "standup", title: "Standup", startDate: cal.date(bySettingHour: 9, minute: 0, second: 0, of: Date())!,
                                        endDate: nine, isAllDay: false, colorHex: "#3B82F6"),
                      CalendarEventItem(id: "review", title: "Design review", startDate: cal.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!,
                                        endDate: cal.date(bySettingHour: 13, minute: 0, second: 0, of: Date())!, isAllDay: false, colorHex: "#22AA5A")]
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            try write(TimeboxRail(board: store.board, day: today, isToday: true, events: events, selected: nil,
                                  onSelect: { _ in }, onDropTask: { _, _ in }, onRetime: { _, _, _ in }, onClear: { _ in }, onAddEventAsTask: { _ in },
                                  proposal: DayPlanner.Proposal(blocks: [], leftOver: [], focus: [.init(start: 16 * 60 + 30, minutes: 30, taskId: nil)]),
                                  focusSpans: [FocusBlocks.Span(start: nine, end: nine.addingTimeInterval(25 * 60))])
                        .background(SettingsTheme.page),
                      "focus-on-the-day", width: TimeboxRail.width, height: 900, dark: dark)
        }
    }
}
