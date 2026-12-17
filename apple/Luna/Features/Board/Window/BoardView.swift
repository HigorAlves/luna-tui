import SwiftUI
import LunaDesign
import AppKit

/// The one board, as the Luna UI Study draws it: the eight stages under
/// their groups (Plan · Make · Ship), Done folded to a rail; the band with
/// the view's name and a summary, Board | Today, Filter, Display and New task.
/// Today mode is the days beside today's timebox. Cards are `BoardCardView`;
/// the inspector shows the selected one.
struct BoardView: View {
    @Binding var selectedTask: UUID?
    @Binding var filter: BoardLogic.Filter
    let onOpenSession: (UUID) -> Void
    /// The window's inspector, toggled from the end of the board's band.
    var inspector: Binding<Bool>? = nil
    /// The window's Inbox mode: what needs you, in place of the board's columns and Today.
    var inboxMode = false

    @Environment(BoardStore.self) var store
    @Environment(RunController.self) var runs
    @Environment(BoardNavigator.self) var nav
    @Environment(SlackInbox.self) var slackInbox
    @Environment(TeamsInbox.self) var teamsInbox
    @Environment(InboxNeeds.self) var inboxNeeds
    @Environment(InboxMachine.self) var inboxMachine
    @Environment(InboxTeamsPane.self) var teamsPane
    @Environment(IslandState.self) var island
    @Environment(PomodoroEngine.self) var pomodoro
    @State var focused: UUID?
    @State private var dragging: UUID?
    @State private var targeted: String?
    @State var quickAdd: String?
    @State var sheet: NewTaskDraft?
    @State private var showDisplay = false
    @State private var showFilter = false
    @State private var error: String?
    /// A choice Start offers in place of one that can't run: the user's click runs on it.
    @State private var errorOffer: (task: UUID, choice: HarnessChoice)?
    /// ⇧-clicked cards, for the bulk bar.
    @State var selection: Set<UUID> = []
    /// "Plan my day" and Apple's estimates, shown until kept or discarded.
    @State private var proposal: DayPlanner.Proposal?
    @State private var estimates: [PlanSuggestions.Suggestion] = []
    /// The day Today shows; nil is today.
    @State private var day: String?
    /// A shown day's meetings when it is outside the window the calendar keeps (a past day, weeks ahead).
    @State private var dayEvents: [CalendarEventItem] = []
    /// What the last kept plan changed, for its one undo.
    @State private var planUndo: PlanUndo?
    /// Bumped by each kept plan: its toast's eight seconds start again.
    @State private var planUndoCount = 0
    /// The band's quiet ritual button's list, when the hour offers none.
    @State private var showRituals = false
    /// The Inbox's ringed item: the arrows walk it, A acts on it.
    @State var inboxFocus: String?
    /// The machine's board's keys, held for it.
    @State var keys = KeyDesk()
    @State var heldVerbs = BoardVerbsHeld()
    @FocusState private var hasFocus: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Cards keep their geometry across columns: a moved card flies, it does not jump.
    @Namespace private var cards

    /// A column as shown: its cards after filters, order and the Done window.
    struct Group: Identifiable, Equatable {
        let id: String
        /// The machine's stage, or nil when grouped by something else (read-only).
        let stage: BoardStage?
        var collapsed = false
        let name: String
        let symbol: String
        let tasks: [BoardTask]
    }

    nonisolated static func groups(board: Board, filter: BoardLogic.Filter, waiting: Set<UUID>, running: Set<UUID>,
                                   now: Date = Date()) -> [Group] {
        let shown = BoardLogic.filtered(board.tasks, board: board, filter: filter, waiting: waiting, running: running, now: now)
        let order = board.view.order
        switch board.view.groupBy {
        case .status:
            return BoardStage.allCases.map { st in
                var rows = shown.filter { BoardLogic.stage(of: $0) == st }
                if st == .done { rows = rows.filter { BoardLogic.showsInDone($0, window: board.view.doneWindow, now: now) } }
                return Group(id: st.rawValue, stage: st, collapsed: board.collapsed.contains(st), name: st.name, symbol: st.symbol, tasks: BoardLogic.sorted(rows, by: order))
            }
        case .project:
            let open = shown.filter { !$0.isDone || BoardLogic.showsInDone($0, window: board.view.doneWindow, now: now) }
            return board.projects.filter { p in !p.archived && open.contains { $0.projectId == p.id } }.map { p in
                Group(id: "project-\(p.id)", stage: nil, name: p.name, symbol: "folder", tasks: BoardLogic.sorted(open.filter { $0.projectId == p.id }, by: order))
            } + [Group(id: "project-none", stage: nil, name: "No project", symbol: "tray", tasks: BoardLogic.sorted(open.filter { board.project($0.projectId) == nil }, by: order))]
        case .kind:
            // Only the kinds in use, in the enum's order: an empty "Research" group says nothing.
            return BoardTaskKind.allCases.filter { k in shown.contains { $0.kind == k } }.map { k in
                Group(id: "kind-\(k.rawValue)", stage: nil, name: k.label, symbol: k.symbol, tasks: BoardLogic.sorted(shown.filter { $0.kind == k }, by: order))
            }
        case .agent:
            return AgentKind.allCases.map { k in
                Group(id: k.rawValue, stage: nil, name: k.displayName, symbol: k == .claudeCode ? "sparkle" : k == .apple ? "apple.intelligence" : "cpu",
                      tasks: BoardLogic.sorted(shown.filter { $0.agent == k && !$0.runs.isEmpty }, by: order))
            }
        case .priority:
            return BoardPriority.allCases.reversed().map { p in
                Group(id: p.rawValue, stage: nil, name: p.label, symbol: "cellularbars", tasks: BoardLogic.sorted(shown.filter { $0.effectivePriority == p }, by: order))
            }
        case .label:
            let labels = Array(Set(shown.flatMap(\.labels))).sorted()
            return labels.map { l in Group(id: "label-\(l)", stage: nil, name: l, symbol: "tag", tasks: BoardLogic.sorted(shown.filter { $0.labels.contains(l) }, by: order)) }
                + [Group(id: "label-none", stage: nil, name: "No label", symbol: "tag.slash", tasks: BoardLogic.sorted(shown.filter { $0.labels.isEmpty }, by: order))]
        }
    }

    /// What the columns animate on: which cards sit where, and which columns
    /// are folded. A title or a run line changing is not a move.
    nonisolated static func layoutKey(_ groups: [Group]) -> [String] {
        groups.map { g in "\(g.id)|\(g.collapsed)|" + g.tasks.map(\.id.uuidString).joined(separator: ",") }
    }

    /// Whether a text field or editor in Luna's key window has the cursor.
    static func isTyping(_ window: NSWindow? = NSApp.keyWindow) -> Bool {
        guard let responder = window?.firstResponder else { return false }
        return responder is NSText || responder is NSTextField
    }

    /// Which key the press is, for `BoardKeys`.
    nonisolated static func key(_ press: KeyPress) -> BoardKeys.Key {
        switch press.key {
        case .upArrow: .up
        case .downArrow: .down
        case .leftArrow: .left
        case .rightArrow: .right
        case .space: .space
        case .return: .return
        case .delete, .deleteForward: .delete
        case .escape: .escape
        default: .character(press.characters)
        }
    }

    /// Each open column's width: an equal share of the board's width, never
    /// under the study's 150 pt (below that the board scrolls sideways).
    /// Folded columns are rails; 8 pt between items, 16 pt either side.
    nonisolated static func columnWidth(available: CGFloat, open: Int, rails: Int) -> CGFloat {
        let minimum = BoardColumnView<EmptyView>.width
        guard open > 0 else { return minimum }
        let gaps = CGFloat(max(0, open + rails - 1)) * 8
        let free = available - 32 - gaps - CGFloat(rails) * BoardColumnView<EmptyView>.railWidth
        return max(minimum, (free / CGFloat(open)).rounded(.down))
    }

    /// The header's line on the board: "13 open · 2 waiting on you · 2 agents working".
    nonisolated static func summary(open: Int, waiting: Int, running: Int) -> String {
        var parts = ["\(open) open"]
        if waiting > 0 { parts.append("\(waiting) waiting on you") }
        if running > 0 { parts.append(running == 1 ? "1 agent working" : "\(running) agents working") }
        return parts.joined(separator: " · ")
    }

    /// The band switch: Board · Today.
    static var bands: [ThemedSegment<BoardNavigator.Band>] { [ThemedSegment(id: .board, label: "Board"), ThemedSegment(id: .today, label: "Today")] }

    /// The header's title: the view or the project the sidebar picked.
    nonisolated static func title(filter: BoardLogic.Filter, board: Board) -> String {
        if let v = filter.view { return v }
        if let p = board.project(filter.project) { return p.name }
        return BoardSidebar.savedView(filter)?.label ?? "Board"
    }

    /// The header's line while something filters: "4 of 10 open match".
    nonisolated static func summary(matching: Int, open: Int) -> String { "\(matching) of \(open) open match" }

    /// The cards a key or the bulk bar acts on: the selection when there is one, else the focused card.
    nonisolated static func acting(selection: Set<UUID>, focused: UUID?) -> [UUID] {
        selection.isEmpty ? focused.map { [$0] } ?? [] : Array(selection)
    }

    /// The selection, less the cards no longer shown (filtered out, deleted, past the Done window).
    nonisolated static func pruned(_ selection: Set<UUID>, shown groups: [Group]) -> Set<UUID> {
        selection.intersection(groups.flatMap { $0.tasks.map(\.id) })
    }

    /// The stages the bulk bar's Move to lists: those the machine's `moves` let at least one selected card go to.
    nonisolated static func bulkTargets(_ ids: Set<UUID>, board: Board) -> [BoardStage] {
        let cards = board.tasks.filter { ids.contains($0.id) }
        return BoardStage.allCases.filter { st in
            cards.contains { BoardLogic.stage(of: $0) != st && BoardLogic.moveRefusal($0, to: st, in: board) == nil }
        }
    }

    /// Quick add's ⇧↩: the sheet, with everything its tokens said.
    nonisolated static func quickDraft(_ title: String, board b: Board, project fallback: UUID?, day: String?) -> NewTaskDraft {
        let p = CaptureParser.parse(title, labels: b.labels.map(\.name), projects: b.projects.map(\.name))
        let project = p.project.flatMap { name in b.projects.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.id } ?? fallback
        return NewTaskDraft(title: p.title.isEmpty ? title : p.title, project: project, labels: p.labels.joined(separator: ", "),
                            estimate: p.estimateMinutes, day: p.day ?? day, startMinute: p.startMinute, priority: p.priority ?? .none)
    }

    private var board: Board { store.board }

    var body: some View {
        // With no Harness, or one that can't be used, the screen is the one page (`HarnessGate`); the board's own
        // failure to read is that page too.
        HarnessGate(subject: .init(name: inboxMode ? "The Inbox" : nav.today ? "Today" : "The board"), isSetUp: board.hasMachine,
                    screenProblem: board.machine?.failure, offersBoardExport: true) { connected }
    }

    @ViewBuilder private var connected: some View {
        let b = board
        let today = store.today
        // A clock turning redraws the cards (clocks are `Date()`-derived).
        let _ = store.clockTick
        let waiting = runs.waiting(in: b)
        let running = runs.running(in: b)
        // Only what the shown mode reads, once a draw: a streamed reply redraws
        // the window 30 times a second. A ritual reads the whole board; Today
        // the filtered cards; the board its groups too.
        let showsColumns = !inboxMode && nav.ritual == nil && nav.band == .board
        // What needs you: the band's count from the cache (worked out once per
        // change, `InboxNeeds`), the Inbox's list only while it shows.
        let needs = inboxNeeds.snapshot
        let inInbox = inboxMode
        let filtered = filter != BoardLogic.Filter()
        // Slack's tab: its open count is its tab's and All's; what asks you joins the badge and the header. With no machine it says to connect one.
        let slack = slackInbox
        let slackTab = inInbox ? InboxSlack.tab(sections: slack.sections) : nil
        // Teams' tab beside it, once signed in (or while Teams refused the sign-in it had): the same.
        let teams = teamsInbox
        let teamsTab = inInbox ? InboxTeams.tab(shows: teams.showsTab,
                                                sections: teams.sections) : nil
        // The machine's Inbox, the board's filter narrowing its tickets.
        let machineRows = inInbox ? InboxMachine.rows(asks: needs.items, items: needs.machine ?? []).filter { row in
            guard filtered else { return true }
            return row.task.flatMap { id in b.tasks.first { $0.id == id } }.map { !BoardLogic.filtered([$0], board: b, filter: filter, waiting: waiting, running: running).isEmpty } ?? false
        } : []
        // The header's "N need you": the one rule, the badge's (`Inbox.needsYouCount`).
        let needsYou = needs.count
        let shownNeedsYou = filtered && inInbox ? machineRows.count : needsYou
        let chats = [slackTab, teamsTab].compactMap { $0 }
        let inboxTab = InboxMachine.chip(nav.inboxTab, more: chats)
        let onSlack = inInbox && inboxTab == InboxSlack.tabId
        let onTeams = inInbox && inboxTab == InboxTeams.tabId
        let groups = showsColumns ? Self.groups(board: b, filter: filter, waiting: waiting, running: running) : []
        let matching = nav.ritual == nil ? BoardLogic.filtered(b.tasks, board: b, filter: filter, waiting: waiting, running: running) : []
        let dayLine = !inboxMode && nav.ritual == nil && nav.today ? daySummary(b, matching: matching, today: today) : ""
        let shown = matching.count
        let narrows = BoardFilterBar.shows(filter)
        // The machine's board has the registry's keys; Today, the Inbox and the rituals keep theirs.
        let keyed = b.machine != nil && showsColumns
        let machineKeyed = inInbox && !onSlack && !onTeams
        let registryKeys = keyed || onSlack && slack.isSetUp || machineKeyed
        let page = VStack(spacing: 0) {
          if !inboxMode, let r = nav.ritual {
            // A ritual is a mode of Today: its steps in place of the band and the columns.
            ritualView(r, b, today: today, running: running)
          } else {
            header(b, today: today, running: running.count, waiting: waiting.count, groups: groups,
                   matching: matching.filter { !$0.isDone }.count, dayLine: dayLine, inbox: shownNeedsYou,
                   needsYou: needsYou, onSlack: onSlack, onTeams: onTeams)
            if narrows {
                BoardFilterBar(filter: $filter, board: b, waiting: waiting, running: running, headerOpen: showFilter)
                Divider()
            }
            HStack(spacing: 0) {
                if inInbox { machineInboxView(machineRows, b, needs.facts, tab: inboxTab, extras: (slackTab.map { [slackExtra($0, b)] } ?? []) + (teamsTab.map { [teamsExtra($0, b)] } ?? [])) }
                else if nav.today, !inboxMode { todayView(b, matching: matching, today: today, running: running) }
                else if b.view.layout == .list { list(groups, b) }
                else { columns(groups, b, today: today) }
            }
            .overlay {
                // Columns stay; the board says so once, with a way out.
                if !inboxMode, shown == 0, narrows || !filter.query.isEmpty, !b.tasks.isEmpty { noMatch }
            }
            if !narrows, !inboxMode, BoardLogic.hiddenLine(total: b.tasks.count, shown: shown) != nil {
                Divider()
                footer(b, shown: shown)
            }
          }
        }
        let m = Mode(b: b, today: today, groups: groups, waiting: waiting, running: running, showsColumns: showsColumns,
                     keyed: keyed, machineKeyed: machineKeyed, registryKeys: registryKeys)
        lifecycle(sheets(keyboard(page, m), m), m)
    }

    /// What the draw worked out once, for the three layers around the page: each type-checks apart.
    private struct Mode {
        let b: Board, today: String, groups: [Group], waiting: Set<UUID>, running: Set<UUID>
        let showsColumns: Bool, keyed: Bool, machineKeyed: Bool, registryKeys: Bool
    }

    /// The keys: the registry's on the machine's board, the board's table elsewhere.
    private func keyboard<V: View>(_ page: V, _ m: Mode) -> some View {
        let (b, groups, waiting, running) = (m.b, m.groups, m.waiting, m.running)
        let (keyed, machineKeyed, registryKeys, showsColumns) = (m.keyed, m.machineKeyed, m.registryKeys, m.showsColumns)
        return page
        .modifier(BoardKeyed(onMachine: keyed, desk: keys, source: { machineKeys(groups, b) }))
        // The machine's Slack tab and its board have the registry's keys, which take them only from no one.
        .focusable(!registryKeys).focusEffectDisabled().focused($hasFocus)
        .onChange(of: registryKeys) { _, owns in hasFocus = !owns }
        .onKeyPress(phases: .down) { press in
            // Typing in a field (quick add, a title, the search) is typing:
            // no letter, ⏎ or ⌫ is the board's while a field has the cursor.
            guard inboxMode || nav.ritual == nil, !keyed, !machineKeyed, !Self.isTyping() else { return .ignored }
            guard let action = BoardKeys.action(for: Self.key(press), command: press.modifiers.contains(.command), shift: press.modifiers.contains(.shift),
                                                control: press.modifiers.contains(.control), option: press.modifiers.contains(.option)) else { return .ignored }
            // Today hides the board's grid: only the keys that need none act there.
            guard inboxMode || !nav.today || BoardKeys.worksInToday(action) else { return .ignored }
            // The Inbox takes its own keys (`InboxKeys`); the bands' and the search's stay.
            guard !inboxMode || BoardKeys.worksInInbox(action) else { return .ignored }
            perform(action, groups: showsColumns ? groups : Self.groups(board: b, filter: filter, waiting: waiting, running: running), board: b)
            return .handled
        }
        // A card picked opens its ticket beside the board, which came last: the board keeps hearing until it is clicked.
        .task(id: selectedTask) {
            guard keyed, selectedTask != nil else { return }
            try? await Task.sleep(for: .milliseconds(80))
            if !Task.isCancelled { keys.raise() }
        }
    }

    /// The sheets, the start error and the toasts.
    private func sheets<V: View>(_ page: V, _ m: Mode) -> some View {
        let (b, keyed, machineKeyed, registryKeys) = (m.b, m.keyed, m.machineKeyed, m.registryKeys)
        return page
        .modifier(BoardAnswers(store: store, desk: keyed || machineKeyed ? keys : nil, onAnswered: { hasFocus = !registryKeys }))
        .sheet(item: $sheet) { d in NewTaskSheet(board: b, draft: d, onCreate: create) }
        .alert("Could not start", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil; errorOffer = nil } })) {
            if let offer = errorOffer {
                Button("Run on \(offer.choice.name)") { runs.start(offer.task, on: offer.choice); error = nil; errorOffer = nil }
            }
            Button(errorOffer == nil ? "OK" : "Not now", role: errorOffer == nil ? nil : .cancel) { error = nil; errorOffer = nil }
        } message: { Text(error ?? "") }
        .overlay(alignment: .bottom) { toasts(b) }
    }

    /// What loads, prunes and follows as the board lives.
    private func lifecycle<V: View>(_ page: V, _ m: Mode) -> some View {
        let (b, today, groups) = (m.b, m.today, m.groups)
        return page
        .onAppear { load() }
        // A card filtered out or deleted leaves the selection: the bulk bar acts only on what shows.
        .onChange(of: Self.layoutKey(groups)) { _, _ in
            let kept = Self.pruned(selection, shown: groups)
            if kept != selection { selection = kept }
        }
        // A day outside the calendar's window is read once, when it is shown.
        .task(id: nav.today && !inboxMode ? shownDay(today) : nil) {
            guard nav.today, !inboxMode, let date = BoardLogic.date(ofDay: shownDay(today)), !CalendarService.holds(date) else { dayEvents = []; return }
            dayEvents = await nav.events(on: date)
        }
        // The sidebar's old "Waiting on you" is the Inbox now: a filter naming it opens the Inbox.
        .onChange(of: filter.view) { _, _ in openInboxIfAsked() }
        .onChange(of: b.savedViews) { _, _ in
            // A view deleted (here or on another Mac) leaves its tokens, not its name.
            if let v = filter.view, !BoardSidebar.viewExists(v, in: store.board) { filter.view = nil }
        }
        .onChange(of: runs.lastError?.task) { _, _ in
            if let e = runs.lastError { error = e.message; errorOffer = e.offer.map { (e.task, $0) }; runs.clearError() }
        }
        .onChange(of: nav.openTask) { _, id in
            guard let id else { return }
            focused = id; selectedTask = id; nav.openTask = nil
        }
    }

    private func load() {
        openInboxIfAsked()
        hasFocus = !(store.board.machine != nil && nav.ritual == nil && (!inboxMode && nav.band == .board || inboxMode && inboxMachine.isOn)) && !(inboxMode && nav.inboxTab == InboxSlack.tabId && slackInbox.isSetUp)
        if let id = nav.openTask { focused = id; selectedTask = id; nav.openTask = nil }
    }

    /// A filter naming the old view: the Inbox opens, the token goes.
    private func openInboxIfAsked() {
        guard Inbox.opensInbox(filter) else { return }
        filter = Inbox.leavingOldView(filter)
        nav.showInbox()
    }

    // MARK: - Pieces

    /// Slack's tab in the Inbox: the list and the thread, and its keys while it shows.
    private func slackExtra(_ tab: Inbox.Tab, _ b: Board) -> InboxExtraTab {
        InboxExtraTab(tab: tab, content: {
            AnyView(InboxSlackView(board: b, onOpen: { id in focused = id; selectedTask = id }))
        }, ownsKeys: slackInbox.isSetUp)
    }

    /// Teams' tab in the Inbox: the list and the thread, its keys, and the segment on the tab row.
    private func teamsExtra(_ tab: Inbox.Tab, _ b: Board) -> InboxExtraTab {
        InboxExtraTab(tab: tab, content: {
            AnyView(InboxTeamsView(board: b, onOpen: { id in focused = id; selectedTask = id }))
        }, onKey: { key, mods in
            guard let k = InboxTeams.key(for: key, command: mods.contains(.command), control: mods.contains(.control),
                                         option: mods.contains(.option)) else { return false }
            return teamsPane.perform(k, store: store)
        }, accessory: { AnyView(InboxTeamsSegment()) })
    }

    private func header(_ b: Board, today: String, running: Int, waiting: Int, groups: [Group], matching: Int, dayLine: String,
                        inbox: Int, needsYou: Int, onSlack: Bool, onTeams: Bool) -> some View {
        let open = b.tasks.filter { !$0.isDone }.count
        let filtering = filter.activeCount > 0 || !filter.query.isEmpty
        let inInbox = inboxMode
        return WindowBand {
            VStack(alignment: .leading, spacing: 1) {
                Text(onTeams ? InboxTeams.title : inInbox ? InboxSlack.title(slackShown: onSlack) : nav.today ? TodayPlan.title(day: shownDay(today), today: today) : Self.title(filter: filter, board: b))
                    .font(.system(size: 13, weight: .semibold))
                Text(onSlack ? slackInbox.headline
                             : onTeams ? teamsInbox.headline
                             : inInbox ? Inbox.summary(count: inbox, of: filtering ? needsYou : nil)
                             : nav.today ? dayLine
                             : filtering ? Self.summary(matching: matching, open: open)
                             : Self.summary(open: open, waiting: waiting, running: running))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            controls(b, groups: groups, onSlack: onSlack, onTeams: onTeams)
        } trailing: {
            // The Inbox acts in place, as the study draws it: no inspector toggle (Open still opens it).
            if !inInbox, let inspector { InspectorToggle(isOn: inspector) }
        }
    }

    /// Board | Today, Filter, Display, the rituals, New task; the Inbox has Filter only.
    @ViewBuilder private func controls(_ b: Board, groups: [Group], onSlack: Bool, onTeams: Bool) -> some View {
        if !inboxMode {
            ThemedSegments(segments: Self.bands, selection: Binding(get: { nav.band }, set: { nav.band = $0 }), raised: true)
                .fixedSize()
                .help("Board: every task by its stage (F toggles Today). Today: the days, every task on the day you put it.")
        }
        if onSlack {
            // Slack's band, as the study draws it: the switch and Refresh; the board's Filter doesn't reach Slack.
            let slack = slackInbox
            ComposerChip(open: slack.reading, help: "Read Slack now", chevron: false, action: { Task { await slack.refresh() } }) {
                Label(slack.reading ? "Reading…" : "Refresh", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(slack.reading || !slack.isSetUp)
        } else if onTeams {
            // Teams' band, as the study draws it: the switch and Read now (Teams has no live channel).
            let teams = teamsInbox
            ComposerChip(open: teams.reading, help: "Ask Teams now: channels waiting on your admin are tried again", chevron: false,
                         action: { Task { await teams.refresh() } }) {
                Label(teams.reading ? "Reading…" : "Read now", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(teams.reading)
        } else {
            filterAndModes(b, groups: groups)
        }
    }

    @ViewBuilder private func filterAndModes(_ b: Board, groups: [Group]) -> some View {
        let count = filter.activeCount
        ComposerChip(open: showFilter || count > 0, help: "Project, stage, type, priority, label, agent, runs, due", chevron: false,
                     action: { showFilter.toggle() }) {
            HStack(spacing: 6) {
                Label("Filter", systemImage: "line.3.horizontal.decrease")
                if count > 0 {
                    Text("\(count)").font(.system(size: 10.5, weight: .bold)).monospacedDigit()
                        .foregroundStyle(SettingsTheme.onAccent)
                        .padding(.horizontal, 6).frame(height: 16)
                        .background(SettingsTheme.accent, in: Capsule())
                }
            }
        }
        .popover(isPresented: $showFilter, arrowEdge: .bottom) {
            BoardFilterMenu(filter: $filter, board: b, waiting: runs.waiting(in: b), running: runs.running(in: b),
                            start: BoardFilterCategory.active(filter).first ?? .project)
        }
        if inboxMode {
            // The Inbox's band: Filter only.
        } else if nav.today {
            // Today's band, as the study draws it: Plan my day in place of Display.
            if b.settings.aiSuggestions {
                Button { day = nil; planDay(today: store.today) } label: {
                    Label("Plan my day", systemImage: "sparkles").font(.system(size: 12))
                        .padding(.horizontal, 9).frame(height: 26)
                        .background(WindowChrome.raised, in: .rect(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Lay today's tasks into your free time. Shown first; kept only when you say so. Right-click to estimate them.")
                .contextMenu {
                    Button("Estimate today's tasks", systemImage: "sparkles") { day = nil; estimate(today: store.today) }
                }
            }
        } else {
            ComposerChip(open: showDisplay, help: "Layout, grouping, order, what cards show", chevron: false, action: { showDisplay.toggle() }) {
                Label("Display", systemImage: "line.3.horizontal")
            }
            .popover(isPresented: $showDisplay, arrowEdge: .bottom) {
                BoardDisplayMenu(view: Binding(get: { store.board.view }, set: { store.setView($0) }))
            }
        }
        if b.settings.rituals, !inboxMode {
            // One ritual button, the one that fits the hour (the study's Rituals);
            // its right-click holds both. With none offered (between noon and the
            // shutdown hour, or once done), a quiet button still reaches both.
            // ⌘⇧P plans the day from anywhere in the window (`AgentsView`).
            if let r = Rituals.offered(b.settings, today: store.today, minute: TodayPlan.minute(of: Date())) {
                Button { nav.open(r, today: store.today) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: r == .planning ? "sunrise" : "moon")
                        Text(r == .planning ? "Plan the day" : "Shut down")
                        if r == .planning { ListKeycap("⌘⇧P") }
                    }
                    .font(.system(size: 12)).foregroundStyle(SettingsTheme.accent)
                    .padding(.horizontal, 9).frame(height: 26)
                    .background(SettingsTheme.accentWash, in: .rect(cornerRadius: 7, style: .continuous))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(r == .planning ? "Plan the day: review yesterday, choose today, fit the week, timebox" : "Shut down: what you did, what's left, tomorrow")
                .contextMenu { ritualMenu }
            } else {
                Button { showRituals.toggle() } label: {
                    Image(systemName: "sun.horizon").font(.system(size: 12)).foregroundStyle(.secondary)
                        .frame(width: 28, height: 26)
                        .background(WindowChrome.raised, in: .rect(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Rituals: plan the day (⌘⇧P) or shut it down, at any hour")
                .contextMenu { ritualMenu }
                .popover(isPresented: $showRituals, arrowEdge: .bottom) { ritualList }
            }
        }
        if !inboxMode { newTaskButton }
    }

    private var newTaskButton: some View {
        Button { sheet = NewTaskDraft(project: filter.project) } label: {
            Label { Text("New task") } icon: { Image(systemName: "plus").fontWeight(.bold) }
        }
        .buttonStyle(InspectorButtonStyle(tone: .primary))
        .keyboardShortcut("n", modifiers: .command)
        .help("New task, into Intake (⌘N, or C on the board)")
    }

    @ViewBuilder private var ritualMenu: some View {
        Button("Plan the day", systemImage: "sunrise") { nav.open(.planning, today: store.today) }
        Button("Shut down the day", systemImage: "moon") { nav.open(.shutdown, today: store.today) }
    }

    /// The quiet ritual button's list: both rituals, whatever the hour.
    private var ritualList: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach([BoardNavigator.Ritual.planning, .shutdown]) { r in
                Button {
                    showRituals = false
                    nav.open(r, today: store.today)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: r == .planning ? "sunrise" : "moon").foregroundStyle(SettingsTheme.accent).frame(width: 16)
                        Text(r == .planning ? "Plan the day" : "Shut down")
                        Spacer(minLength: 12)
                        if r == .planning { ListKeycap("⌘⇧P") }
                    }
                    .font(.system(size: 12)).padding(.horizontal, 8).frame(height: 28).contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6).frame(width: 200)
    }

    private func pill(_ text: String, hex: String) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Color(hex: hex).opacity(0.18), in: Capsule())
            .foregroundStyle(Color(hex: hex))
    }

    private func column(_ g: Group, _ b: Board, today: String, width: CGFloat = BoardColumnView<EmptyView>.width) -> some View {
        let st = g.stage!
        return BoardColumnView(id: g.id, name: g.name, symbol: g.symbol, stage: st, collapsed: g.collapsed, tasks: g.tasks, dragLine: dragLine(for: st, b), canReorder: b.view.order.takesDrops,
                               quickAdd: $quickAdd,
                               onQuickAdd: { title, open in quickCreate(title, openSheet: open) },
                               onDragStart: { dragging = $0 },
                               onDrop: { id, before in drop(id, to: st, before: before) },
                               onTargeted: { on in if on { targeted = g.id } else if targeted == g.id { targeted = nil } },
                               onCollapse: { on in store.setCollapsed(.done, on) },
                               width: width,
                               onDropTemplate: { tpl in focused = store.use(template: tpl)?.id }) { t in card(t, b) }
    }

    /// The day Today shows.
    private func shownDay(_ today: String) -> String { day ?? today }

    /// Today's band line: what is planned, against the workday, and the meetings.
    private func daySummary(_ b: Board, matching: [BoardTask], today: String) -> String {
        // What the panes below show: the filtered cards (worked out once, in the body), and the day's meetings (never filtered).
        var shown = b
        shown.tasks = matching
        let d = shownDay(today)
        let open = BoardLogic.tasks(onDay: d, of: shown, today: today).filter { !$0.isDone }
        let meetings = events(for: d, today: today).filter { !$0.isAllDay && BoardLogic.dayKey($0.startDate) == d }.count
        return TodayPlan.summary(planned: open.count, capacity: BoardLogic.capacity(of: open, board: b), meetings: meetings)
    }

    /// The calendar's events for the day shown: the live list for the next
    /// two weeks, else that day's own, read when it is shown.
    private func events(for d: String, today: String) -> [CalendarEventItem] {
        guard let date = BoardLogic.date(ofDay: d) else { return [] }
        return CalendarService.holds(date) ? island.calendarEvents : dayEvents
    }

    /// The Today mode: Not planned, the day, the timeline; the filter bar narrows all three, never the meetings.
    private func todayView(_ b: Board, matching: [BoardTask], today: String, running: Set<UUID>) -> some View {
        var shown = b
        shown.tasks = matching
        let d = shownDay(today)
        let line: (BoardTask) -> String? = { t in BoardCardView.nowLine(task: t, session: runs.liveSession(for: t), state: runs.state(of: t)) }
        return TodayView(board: shown, today: today, day: Binding(get: { day ?? today }, set: { day = $0 == today ? nil : $0 }),
                         selected: selectedTask, running: running,
                         // Plan my day's blocks the bar does not hold yet: cards with no estimate.
                         suggested: d == today ? TodayPlan.proposed(proposal?.blocks ?? [], tasks: matching) : [],
                         line: line,
                         onSelect: { id in focused = id; selectedTask = id },
                         onSchedule: { id, to, before in store.schedule(id, on: to, before: before); nav.dragging = nil },
                         onDropTemplate: { tpl, on in focused = store.use(template: tpl, day: on)?.id; nav.dragging = nil },
                         onQuickAdd: { title, on in quickCreate(title, day: on, openSheet: false) },
                         onDragStart: { nav.dragging = .task($0) },
                         prompt: Rituals.prompt(b.settings, today: today, minute: TodayPlan.minute(of: Date())),
                         onRitual: { nav.open($0, today: today) },
                         onNotToday: { r in if r == .planning { store.markPlanned(on: today) } else { store.markShutDown(on: today) } }) {
            rail(shown, day: d, today: today, running: running, line: line)
        }
    }

    /// A day's timeline: Today's, and the rituals' (today while planning, tomorrow at shutdown).
    private func rail(_ shown: Board, day d: String, today: String, running: Set<UUID>, line: @escaping (BoardTask) -> String?) -> some View {
        TimeboxRail(board: shown, day: d, isToday: d == today, events: events(for: d, today: today), selected: selectedTask,
                    running: running, dragging: dragPreview, line: line,
                    onSelect: { id in focused = id; selectedTask = id },
                    onDropTask: { id, minute in timebox(id, at: minute, today: d) },
                    onDropTemplate: { tpl, minute in
                        focused = store.use(template: tpl, day: d, startMinute: minute)?.id
                        nav.dragging = nil
                    },
                    // A block moved keeps its estimate; stretched, its new length is the estimate.
                    onRetime: { id, start, minutes in store.edit(id) { $0.startMinute = start; if let minutes { $0.estimateMinutes = minutes } } },
                    onClear: { id in store.edit(id) { $0.startMinute = nil } },
                    onAddEventAsTask: { e in addEvent(e) },
                    proposal: d == today ? proposal : nil, estimates: d == today ? estimates : [],
                    onKeep: keepSuggestions,
                    onDiscard: { proposal = nil; estimates = [] },
                    // In a ritual, ⏎ and esc are the ritual's: the banner keeps its buttons only.
                    bannerKeys: nav.ritual == nil,
                    focusSpans: pomodoro.history?.spans ?? [],
                    focusRunning: pomodoro.focusSpans(now: Date()),
                    onRemoveFocus: { id in store.removeFocusBlock(id) })
    }

    /// A ritual, in place of the band and the columns: the whole board (rituals are not filtered).
    /// It reads its own day, stamped as it opened: one that runs past midnight stays the evening's.
    private func ritualView(_ r: BoardNavigator.Ritual, _ b: Board, today: String, running: Set<UUID>) -> some View {
        let line: (BoardTask) -> String? = { t in BoardCardView.nowLine(task: t, session: runs.liveSession(for: t), state: runs.state(of: t)) }
        let today = nav.day(of: r, today: today)
        return RitualView(ritual: r, board: b, today: today, events: { events(for: $0, today: today) }, running: running, selected: selectedTask,
                          proposal: proposal, onPlanDay: b.settings.aiSuggestions ? { planDay(today: today) } : nil,
                          onKeep: keepSuggestions, onDiscard: { proposal = nil; estimates = [] },
                          onSelect: { id in focused = id; selectedTask = id }, line: line) { d in
            rail(b, day: d, today: today, running: running, line: line)
        }
        // Another ritual is another view: its step's cards are worked out as it shows.
        .id(r)
    }

    /// What the timeline's drop preview shows: the dragged card's or template's title and estimate.
    private var dragPreview: (title: String, estimate: Int?)? {
        switch nav.dragging {
        case .task(let id)?: store.task(id).map { ($0.title, $0.estimateMinutes) }
        case .template(let id)?: store.board.templates.first { $0.id == id }.map { ($0.title, $0.estimateMinutes) }
        case nil: nil
        }
    }

    private func deselect() {
        focused = nil; selectedTask = nil; selection = []
    }

    private func columns(_ groups: [Group], _ b: Board, today: String) -> some View {
        // Under a GeometryReader the columns' width is theirs alone: a bare
        // horizontal ScrollView reports its content as the window's minimum.
        GeometryReader { geo in
        let width = Self.columnWidth(available: geo.size.width, open: groups.filter { !$0.collapsed }.count,
                                     rails: groups.filter(\.collapsed).count)
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 8) {
                if b.view.groupBy == .status {
                    // Plan · Make · Ship, each over its stages; Done's rail sits in Ship.
                    ForEach(BoardStage.Group.allCases, id: \.self) { stageGroup in
                        VStack(alignment: .leading, spacing: 8) {
                            groupHeader(stageGroup.label)
                            HStack(alignment: .top, spacing: 8) {
                                ForEach(groups.filter { $0.stage?.group == stageGroup }) { g in column(g, b, today: today, width: width) }
                            }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                } else {
                    ForEach(groups) { g in
                        BoardColumnView(id: g.id, name: g.name, symbol: g.symbol, tasks: g.tasks, dragLine: nil, canReorder: false,
                                        quickAdd: .constant(nil), onQuickAdd: { _, _ in }, onDragStart: { _ in }, onDrop: { _, _ in false },
                                        onTargeted: { _ in }, onCollapse: { _ in }, editable: false, width: width) { t in card(t, b) }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .animation(Motion.select(reduceMotion), value: Self.layoutKey(groups))
        }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { deselect() }
    }

    private func groupHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 10, weight: .bold)).tracking(0.7).foregroundStyle(.tertiary)
            .padding(.horizontal, 4).padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1) }
            .accessibilityAddTraits(.isHeader)
    }

    /// The list: each group's header over its rows. The window's own rows,
    /// never a stock selecting List, which goes grey when the window is not
    /// key; a click focuses the row and opens it, as a card's does.
    private func list(_ groups: [Group], _ b: Board) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(groups) { g in
                    Label("\(g.name) · \(g.tasks.count)", systemImage: g.symbol)
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 4)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(g.tasks) { t in listRow(t, b) }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 14)
        }
    }

    private func listRow(_ t: BoardTask, _ b: Board) -> some View {
        let s = runs.liveSession(for: t)
        let on = selectedTask == t.id || selection.contains(t.id)
        return HStack(spacing: 8) {
            Button { store.setDone(t.id, !t.isDone) } label: {
                Image(systemName: t.isDone ? "checkmark.circle.fill" : "circle")
            }
            .buttonStyle(.plain)
            .help(t.isDone ? "Mark as not done" : "Mark as done")
            if let id = b.displayId(of: t) {
                Text(id).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }
            if t.kind != .task { Image(systemName: t.kind.symbol).font(.system(size: 10)).foregroundStyle(.secondary).help(t.kind.label) }
            Text(t.title).font(.system(size: 12.5)).strikethrough(t.isDone).lineLimit(1)
            Spacer()
            if let time = BoardCardView.timeChip(t) { Text(time).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary) }
            if !t.runs.isEmpty {
                RunRing(status: s?.status)
                Text(BoardCardView.runLine(task: t, session: s, state: runs.state(of: t))).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            if let pr = t.pullRequest { Text(BoardLogic.prChip(pr).text).font(.system(size: 10.5)).foregroundStyle(.secondary) }
            PriorityGlyph(priority: t.effectivePriority)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(on ? SettingsTheme.accentWash : focused == t.id ? Color.primary.opacity(0.05) : Color.clear,
                    in: .rect(cornerRadius: 7, style: .continuous))
        .contentShape(.rect)
        .onTapGesture { pick(t.id) }
        .contextMenu { cardMenu(t, b) }
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// A click on a card or a row: ⇧ or ⌘ adds it to the selection; a
    /// second click on the open one closes it; else it is focused and opened.
    private func pick(_ id: UUID) {
        if NSEvent.modifierFlags.contains(.shift) || NSEvent.modifierFlags.contains(.command) {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else if selectedTask == id {
            selection = []
            focused = nil; selectedTask = nil
        } else {
            selection = []
            focused = id; selectedTask = id
        }
        if board.machine != nil, !inboxMode, nav.band == .board { keys.refocus() } else { hasFocus = true }
    }

    /// No card left: one line, and Clear.
    private var noMatch: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
            Text("No task matches.")
            Button("Clear filters") { filter = filter.cleared; filter.query = "" }
                .buttonStyle(.plain).foregroundStyle(SettingsTheme.accent)
        }
        .font(.system(size: 12)).foregroundStyle(.secondary)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(WindowChrome.raised, in: .rect(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }

    private func footer(_ b: Board, shown: Int) -> some View {
        HStack(spacing: 10) {
            if let hidden = BoardLogic.hiddenLine(total: b.tasks.count, shown: shown) {
                Text(hidden)
                Button("Clear") { filter.query = "" }.buttonStyle(.link)
            }
            Spacer()
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
        .padding(.horizontal, 16).padding(.vertical, 6)
    }

    private func card(_ t: BoardTask, _ b: Board) -> some View {
        let canStart = runs.canStart(t)
        return BoardCardView(task: t, context: .init(t, in: b), view: b.view, session: runs.liveSession(for: t), runState: runs.state(of: t),
                      focused: focused == t.id, selected: selection.contains(t.id), canStart: canStart,
                      statusColumn: nav.today && !inboxMode ? BoardLogic.stage(of: t) : nil,
                      onToggleDone: { store.setDone(t.id, !t.isDone) },
                      onStart: { start(t.id) }, onApprove: { store.approve(t.id) },
                      onEdit: { focused = t.id; selectedTask = t.id },
                      onOpenSession: { openSession(t) }, onOpenPullRequest: { openPR(t) })
            .onTapGesture { pick(t.id) }
            .contextMenu { cardMenu(t, b) }
            .matchedGeometryEffect(id: t.id, in: cards)
            .transition(.opacity.combined(with: .scale(scale: Motion.scale(0.96, reduceMotion))))
    }

    @ViewBuilder private func cardMenu(_ t: BoardTask, _ b: Board) -> some View {
        Button(t.isDone ? "Mark as not done" : "Mark as done", systemImage: t.isDone ? "circle" : "checkmark.circle") { store.setDone(t.id, !t.isDone) }
        if BoardLogic.canApprove(t) {
            Button("Approve", systemImage: "checkmark.seal") { store.approve(t.id) }
        }
        if let s = runs.liveSession(for: t) {
            Button("Open session", systemImage: "bubble.left") { onOpenSession(s.id) }
        } else if runs.canStart(t) {
            Button("Start", systemImage: "play.fill") { start(t.id) }
        }
        if t.pullRequest != nil { Button("Open pull request", systemImage: "arrow.up.right.square") { openPR(t) } }
        Button("Open card", systemImage: "sidebar.trailing") { selectedTask = t.id }
        Button("Open full page", systemImage: "arrow.up.left.and.arrow.down.right") { openPage(t.id) }
        // Only where the machine's `moves` let it go.
        let current = BoardLogic.stage(of: t)
        let targets = BoardLogic.reachable(t, in: b).filter { $0 != current }
        if !targets.isEmpty {
            Menu("Move to") {
                ForEach(targets, id: \.self) { st in
                    Button { drop(t.id, to: st, before: nil) } label: { Label(st.name, systemImage: st.symbol) }
                }
            }
        }
        Menu("Project") {
            Button("No project") { store.edit(t.id) { $0.projectId = nil } }
            ForEach(b.projects.filter { !$0.archived && !$0.paused }) { p in
                Button(p.name) { setProject(t.id, p.id) }
            }
        }
        if b.settings.templates {
            Button("Save as template", systemImage: "square.on.square") { _ = store.template(from: t.id) }
        }
        Button("Duplicate", systemImage: "plus.square.on.square") { duplicate(t) }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { delete([t.id]) }
    }

    private func toasts(_ b: Board) -> some View {
        ZStack {
            if !selection.isEmpty { bulkBar(b) }
            if let undo = planUndo { planUndoToast(undo) }
        }
        .animation(Motion.pop(reduceMotion), value: selection.isEmpty)
    }

    /// ⇧-clicked cards: complete, move or delete them together.
    private func bulkBar(_ b: Board) -> some View {
        HStack(spacing: 10) {
            Text("\(selection.count) selected").font(.system(size: 12, weight: .semibold))
            Button("Complete", systemImage: "checkmark.circle") { for id in selection { store.setDone(id, true) }; selection = [] }
            // Each card goes through the gate: one it can't take stays where it is.
            Menu {
                ForEach(Self.bulkTargets(selection, board: b), id: \.self) { st in
                    Button { for id in selection { store.place(id, to: st) }; selection = [] } label: { Label(st.name, systemImage: st.symbol) }
                }
            } label: { Label("Move to", systemImage: "arrow.right") }
            .fixedSize()
            Button("Delete", systemImage: "trash", role: .destructive) { delete(Array(selection)) }
            Button { selection = [] } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).help("Clear the selection (esc)")
        }
        .controlSize(.small)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .padding(.bottom, 40)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: - Suggestions

    /// Plan my day: today's tasks with no estimate are estimated first from
    /// their description and criteria (Apple's model, on the Mac), then laid
    /// into the free time with those lengths. Without the model, the plan
    /// goes ahead with half an hour for each. Both are shown; Keep keeps both.
    private func planDay(today: String) {
        let b = store.board
        let unestimated = store.tasks(onDay: today).filter { !$0.isDone && $0.estimateMinutes == nil && !TodayPlan.isTimed($0, on: today) }
        Task {
            var guesses: [PlanSuggestions.Suggestion] = []
            if !unestimated.isEmpty { guesses = (try? await PlanSuggestions.estimate(unestimated, labels: b.labels.map(\.name))) ?? [] }
            var planned = store.board
            for g in guesses { if let i = planned.tasks.firstIndex(where: { $0.id == g.taskId }) { planned.tasks[i].estimateMinutes = g.minutes } }
            estimates = guesses
            var plan = DayPlanner.plan(board: planned, today: today, events: island.calendarEvents, now: Date())
            // Focus blocks in the gaps left, enough to meet the daily goal.
            let engine = pomodoro, config = island.pomodoroConfig
            plan.focus = FocusBlocks.suggest(board: planned, today: today, events: island.calendarEvents, taskBlocks: plan.blocks,
                                             goalMinutes: config.dailyGoalMinutes,
                                             focusedMinutes: engine.store.days.first { $0.date == today }?.minutes ?? 0,
                                             focusMinutes: Int(config.focusMinutes), now: Date())
            proposal = plan
        }
    }

    private func estimate(today: String) {
        let b = store.board
        let open = store.tasks(onDay: today).filter { !$0.isDone && $0.estimateMinutes == nil }
        guard !open.isEmpty else { error = "Every task for today already has an estimate."; return }
        Task {
            do { estimates = try await PlanSuggestions.estimate(open, labels: b.labels.map(\.name)) }
            catch { self.error = error.localizedDescription }
        }
    }

    typealias PlanUndo = BoardPlanUndo

    nonisolated static func undoPlan(_ undo: PlanUndo, in b: inout Board) { undo.undo(in: &b) }

    /// The toast's line: "Planned 2 tasks", "Planned 1 focus block", "Planned 1 task and 2 focus blocks".
    nonisolated static func planLine(tasks: Int, blocks: Int) -> String {
        let parts = [tasks > 0 ? "\(tasks) task\(tasks == 1 ? "" : "s")" : nil,
                     blocks > 0 ? "\(blocks) focus block\(blocks == 1 ? "" : "s")" : nil].compactMap { $0 }
        return "Planned " + parts.joined(separator: " and ")
    }

    /// Keep what was proposed, as one change with one undo. A card carried
    /// from an earlier day is put on today with its block.
    private func keepSuggestions() {
        var undo = PlanUndo()
        let today = store.today
        func was(_ t: BoardTask) -> PlanUndo.Was { PlanUndo.Was(day: t.day, start: t.startMinute, estimate: t.estimateMinutes, labels: t.labels) }
        if let p = proposal {
            for block in p.blocks {
                guard let t = store.task(block.taskId) else { continue }
                undo.tasks[t.id] = was(t)
            }
            if !p.focus.isEmpty { undo.focusBlocks = store.keepFocusBlocks(p.focus, on: today) }
            store.applyDayPlan(p.blocks, on: today)
        }
        if !estimates.isEmpty {
            for s in estimates { if let t = store.task(s.taskId), undo.tasks[t.id] == nil { undo.tasks[t.id] = was(t) } }
            store.setEstimates(estimates)
        }
        proposal = nil; estimates = []
        planUndo = undo.isEmpty ? nil : undo
        planUndoCount += 1
    }

    private func planUndoToast(_ undo: PlanUndo) -> some View {
        HStack(spacing: 10) {
            Text(Self.planLine(tasks: undo.tasks.count, blocks: undo.focusBlocks.count))
            Button("Undo") {
                store.undoPlan(undo)
                planUndo = nil
            }
            .buttonStyle(.link)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .padding(.bottom, 40)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        // Each kept plan gets its own eight seconds; a cancelled wait clears nothing.
        .task(id: planUndoCount) {
            do { try await Task.sleep(for: .seconds(8)); planUndo = nil } catch {}
        }
    }

    // MARK: - Doing

    /// A new task lands in Intake; Create and triage moves it to Triage and starts Triage's prompt, your click.
    private func create(_ d: NewTaskDraft, triage: Bool) {
        store.ensureLabels(NewTaskSheet.labels(from: d.labels))
        let t = store.addTask(title: d.title, brief: d.brief, project: d.project, day: d.day, startMinute: d.startMinute,
                              estimate: d.estimate, due: d.hasDue ? d.due : nil, kind: d.kind, priority: d.priority,
                              labels: NewTaskSheet.labels(from: d.labels), model: d.model, mode: d.mode, effort: d.effort, checklist: d.subtasks)
        if !d.acceptance.isEmpty { store.edit(t.id) { $0.acceptance = d.acceptance.map { BoardCheck(text: $0) } } }
        focused = t.id
        guard triage else { return }
        CreateAndTriage.triage(t.id, store: store)
    }

    /// Quick add reads Quick Capture's tokens: `#label @project =45m tomorrow 10am`.
    private func quickCreate(_ title: String, day: String? = nil, openSheet: Bool) {
        let b = board
        if openSheet {
            sheet = Self.quickDraft(title, board: b, project: filter.project, day: day)
            return
        }
        let p = CaptureParser.parse(title, labels: b.labels.map(\.name), projects: b.projects.map(\.name))
        let project = p.project.flatMap { name in b.projects.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.id }
            ?? filter.project
        store.ensureLabels(p.labels)
        let made = store.addTask(title: p.title.isEmpty ? title : p.title, project: project, day: p.day ?? day,
                                 startMinute: p.startMinute, estimate: p.estimateMinutes, priority: p.priority ?? .none, labels: p.labels,
                                 source: .capture)
        focused = made.id
    }

    private func start(_ id: UUID) { runs.start(id) }

    /// The ticket's full page, in place of the board (⌘↩, the inspector, the card's menu).
    func openPage(_ id: UUID) {
        selectedTask = nil
        nav.pageTask = id
    }

    func openSession(_ t: BoardTask) {
        if let s = runs.liveSession(for: t) { onOpenSession(s.id) }
    }

    /// A card's pull request opens in Git, where its checks, review and
    /// actions are; on GitHub when the poll has not read it.
    func openPR(_ t: BoardTask) {
        guard let pr = t.pullRequest else { return }
        nav.open(pullRequest: pr.url)
    }

    /// Your move, through the store's one gate; false when it refused.
    @discardableResult
    private func drop(_ id: UUID, to stage: BoardStage, before: UUID?) -> Bool {
        dragging = nil; targeted = nil
        return store.place(id, to: stage, before: before)
    }

    /// A card dropped on the rail: that day, at that minute; with no estimate
    /// yet it takes the block the preview showed (`BoardLogic.blockMinutes`).
    private func timebox(_ id: UUID, at minute: Int, today: String) {
        dragging = nil; nav.dragging = nil
        let snap = store.board.settings.snapMinutes
        store.schedule(id, on: today, startMinute: minute)
        store.edit(id) { t in
            t.startMinute = minute
            if t.estimateMinutes == nil { t.estimateMinutes = BoardLogic.blockMinutes(nil, snap: snap) }
        }
    }

    private func addEvent(_ e: CalendarEventItem) {
        let c = Calendar.current.dateComponents([.hour, .minute], from: e.startDate)
        let minutes = Int(e.endDate.timeIntervalSince(e.startDate) / 60)
        let t = store.addTask(title: e.title, day: BoardLogic.dayKey(e.startDate),
                              startMinute: e.isAllDay ? nil : (c.hour ?? 0) * 60 + (c.minute ?? 0),
                              estimate: e.isAllDay ? nil : minutes, source: .event)
        store.edit(t.id) { $0.eventRef = e.id }
        focused = t.id; selectedTask = t.id
    }

    private func setProject(_ id: UUID, _ project: UUID) { store.moveToProject(id, project) }

    /// The copy is a new card: in Intake, not done.
    private func duplicate(_ t: BoardTask) {
        if let made = store.duplicate(t.id) { focused = made.id }
    }

    /// Deletes cards, a live run stopped first; one undo brings them all back.
    private func delete(_ ids: [UUID]) {
        runs.delete(ids)
        selection.subtract(ids)
        if let f = focused, ids.contains(f) { focused = nil }
        if let s = selectedTask, ids.contains(s) { selectedTask = nil }
    }

    private func dragLine(for stage: BoardStage, _ b: Board) -> String? {
        guard let dragging, targeted == stage.rawValue, let t = b.tasks.first(where: { $0.id == dragging }) else { return nil }
        return BoardLogic.dropLine(t, to: stage, in: b)
    }

    private func perform(_ action: BoardKeys.Action, groups: [Group], board b: Board) {
        let grid = groups.map { $0.tasks.map(\.id) }
        func position() -> (c: Int, r: Int)? {
            guard let focused else { return nil }
            for (c, col) in grid.enumerated() { if let r = col.firstIndex(of: focused) { return (c, r) } }
            return nil
        }
        func focusFirst() { focused = grid.first { !$0.isEmpty }?.first }
        func task() -> BoardTask? { b.tasks.first { $0.id == focused } }
        switch action {
        case .newTask: sheet = NewTaskDraft(project: filter.project)
        case .quickAdd:
            // Quick add lives in Intake, whichever card has the focus; with no Intake shown, the sheet.
            if b.view.layout == .board, b.view.groupBy == .status { quickAdd = BoardStage.intake.rawValue } else { sheet = NewTaskDraft(project: filter.project) }
        case .advance:
            // The TUI's `a`: Start from Intake; where the machine waits on your yes, its page.
            guard let t = task() else { return }
            if runs.canStart(t) { start(t.id) } else if BoardLogic.canApprove(t) { store.approve(t.id) }
        case .openSession: if let t = task() { openSession(t) }
        case .openPullRequest: if let t = task() { openPR(t) }
        case .open: selectedTask = focused
        case .openSheet: if let f = focused { openPage(f) }
        case .close: selectedTask = nil; focused = nil; quickAdd = nil; selection = []
        case .delete: delete(Self.acting(selection: selection, focused: focused))
        case .toggleDone:
            // The selection together: all done comes back, else all are done.
            let ids = Self.acting(selection: selection, focused: focused)
            let allDone = !ids.isEmpty && ids.allSatisfy { store.task($0)?.isDone == true }
            for id in ids { store.setDone(id, !allDone) }
        case .moveToToday: if let f = focused { store.schedule(f, on: store.today) }
        case .todayMode: if inboxMode { nav.showToday() } else { nav.today.toggle() }
        case .inboxMode: nav.showInbox()
        case .search: nav.focusSearch()
        case .priority(let p):
            for id in Self.acting(selection: selection, focused: focused) { store.edit(id) { $0.priority = p } }
        case .focusUp:
            guard let p = position() else { return focusFirst() }
            focused = grid[p.c][max(0, p.r - 1)]
        case .focusDown:
            guard let p = position() else { return focusFirst() }
            focused = grid[p.c][min(grid[p.c].count - 1, p.r + 1)]
        case .focusLeft, .focusRight:
            guard let p = position() else { return focusFirst() }
            let step = action == .focusLeft ? -1 : 1
            var c = p.c + step
            while c >= 0 && c < grid.count {
                if !grid[c].isEmpty { focused = grid[c][min(p.r, grid[c].count - 1)]; return }
                c += step
            }
        }
    }
}
