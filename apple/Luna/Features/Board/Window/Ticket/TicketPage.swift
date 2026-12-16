import LunaMachine
import LunaDesign
import SwiftUI
import BuddyEngine

/// A ticket of the machine's, whole: on the page as the Luna UI Study's TaskDetail and TaskTimeline draw it, beside the board as its
/// TaskInspector. What it asks and what answers it is the ticket's own `actions`; its tabs are the design's five, then the ones
/// the ticket has data for (a digit each). Both read what the machine says, once for each version of the ticket.
struct TicketPage: View {
    let workspace: TicketWorkspace
    let task: BoardTask
    let order: [UUID]
    let onOpenSession: (UUID) -> Void
    let onBack: () -> Void
    let onOpen: (UUID) -> Void
    @Environment(BoardStore.self) var store
    @Environment(RunController.self) var runs
    @State var desk = KeyDesk()
    /// Beside the board: one column, no rail.
    var compact = false
    var onOpenPage: (() -> Void)? = nil
    @State private var editRequest = 0
    /// The edit key pressed off the Detail tab: the description opens once Detail is on screen.
    @State private var pendingEdit = false
    @FocusState private var commenting: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @Namespace private var underline

    private var board: Board { store.board }
    private var ticket: MachineTicket? { workspace.ticket }
    private var offline: String? { workspace.source.refusal }

    var body: some View {
        Group {
            if compact { inspectorLayout } else { pageLayout }
        }
        .surfaceKeys(desk, source)
        .onAppear { workspace.load() }
        // Opened to be read and answered: the window would give its title's field the cursor.
        // Once its surface is in the window, which is told a turn after it appears. Beside the board, the board keeps the keys.
        .task {
            guard !compact else { return }
            try? await Task.sleep(for: .milliseconds(50))
            if !Task.isCancelled { desk.refocus() }
        }
        .onDisappear { workspace.close() }
        .onChange(of: ticket?.seq) { _, _ in workspace.load() }
        // Back from being away: what it shows is read again.
        .onChange(of: offline) { _, _ in workspace.load() }
        // Beside the board, the board answers.
        .modifier(BoardAnswers(store: store, desk: desk, isOn: !compact))
    }

    private var pageLayout: some View {
        VStack(spacing: 0) {
            band
            GeometryReader { g in
                let zones = TaskPageLayout.zones(width: g.size.width)
                if zones.isWide { wideLayout(zones) } else { narrowLayout }
            }
        }
    }

    private var narrowLayout: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) { pageBody }
                        .padding(.horizontal, 40).padding(.vertical, 22)
                        .frame(maxWidth: 1000, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .clipped()
                TicketFooter(desk: desk)
            }
            if let ticket {
                Rectangle().fill(WindowChrome.hairline).frame(width: 1)
                ScrollView { TaskPropertiesRail(task: task, ticket: ticket, workspace: workspace, store: store, offline: offline, onOpen: open).padding(.horizontal, 20).padding(.vertical, 18) }
                    .frame(width: BoardTaskPage.railWidth).clipped()
            }
        }
    }

    /// Wide: the title, strip and banner across, then the ticket's own text, the workspace with all the leftover width, and the rail. One scroll.
    private func wideLayout(_ zones: TaskPageLayout.Zones) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 10) {
                        title
                        if let ticket { TaskChipsRow(task: task, ticket: ticket, store: store, offline: offline) }
                    }
                    if let ticket {
                        TaskJourneyView(steps: TaskJourney.steps(workspace.journey, column: ticket.column), summaries: Self.summaries(workspace.journey))
                        statusCard(ticket)
                        TicketUnmade(task: task, store: store, offline: offline, desk: desk, onBack: onBack)
                        TicketConflicts(workspace: workspace, task: task)
                        // The ticket's own text is the Detail tab's, so the workspace has all the width but the rail's.
                        HStack(alignment: .top, spacing: TaskPageLayout.gutter) {
                            VStack(alignment: .leading, spacing: 14) {
                                tabs
                                section(wide: true).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(width: zones.workspace, alignment: .leading)
                            TaskPropertiesRail(task: task, ticket: ticket, workspace: workspace, store: store, offline: offline, onOpen: open)
                                .frame(width: zones.rail, alignment: .leading)
                        }
                    } else {
                        TicketUnmade(task: task, store: store, offline: offline, desk: desk, onBack: onBack)
                        TicketOfflineBody(task: task, why: offline)
                    }
                }
                .padding(.vertical, 22).padding(.horizontal, TaskPageLayout.gutter)
                .frame(width: zones.total, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .clipped()
            TicketFooter(desk: desk)
        }
    }

    /// What the machine says of each stage in one line, by stage name.
    nonisolated static func summaries(_ timeline: TaskTimeline?) -> [String: String] {
        var out: [String: String] = [:]
        for stage in timeline?.stages ?? [] { if let text = stage.summary?.text, out[stage.stage] == nil { out[stage.stage] = text } }
        return out
    }

    /// The inspector: its head block (ids, title, four chips, the run strip) over a hairline, the tabs, the tab, the comment box.
    private var inspectorLayout: some View {
        VStack(spacing: 0) {
            // All of it scrolls but the comment box: a pinned head would take a short window's height from the rows under it.
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 10) {
                        head
                        title
                        if let ticket {
                            TaskChipsRow(task: task, ticket: ticket, store: store, offline: offline, compact: true)
                            if let card = TaskRunWords.card(ticket, workspace.detail, now: Date()), !ticket.waitingOnYou {
                                TaskRunStripLine(card: card, live: runs.liveSession(for: task).map { live in { onOpenSession(live.id) } })
                            } else if workspace.status.waits || offline != nil {
                                TaskWaitingStrip(text: offline ?? workspace.status.text, offline: offline != nil, onOpen: onOpenPage)
                            }
                            if let activity = TaskRunWords.activity(ticket) { TaskActivityLine(activity: activity) }
                        }
                    }
                    .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 12)
                    .overlay(alignment: .bottom) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
                    if let ticket {
                        inspectorTabs
                            .padding(.horizontal, 16)
                            .overlay(alignment: .bottom) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
                        VStack(alignment: .leading, spacing: 12) {
                            TicketUnmade(task: task, store: store, offline: offline, desk: desk, onBack: onBack)
                            TicketConflicts(workspace: workspace, task: task)
                            inspectorContent(ticket)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 10)
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            TicketUnmade(task: task, store: store, offline: offline, desk: desk, onBack: onBack)
                            TicketOfflineBody(task: task, why: offline)
                        }
                        .padding(16)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .clipped()
            if let ticket {
                TaskCommentBox(text: Bindable(workspace).comment, canComment: offline == nil, toAgent: ticket.execution == .session, onSend: comment, focus: $commenting)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .overlay(alignment: .top) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
            }
        }
    }

    // MARK: - Top

    private var band: some View {
        WindowBand {
            InspectorIconButton(symbol: "chevron.left", help: "Back to the board (esc)") { onBack() }
            HStack(spacing: 6) {
                Button("Board") { onBack() }.buttonStyle(.plain).foregroundStyle(.secondary)
                Text("/").foregroundStyle(.tertiary)
                if let p = ticket?.projectRef.map({ ($0.name, $0.hue) }) ?? board.project(task.projectId).map({ ($0.name, $0.hue) }) {
                    Circle().fill(Color(hex: BoardPalette.hex(p.1))).frame(width: 6, height: 6)
                    Text(p.0).foregroundStyle(.secondary)
                    Text("/").foregroundStyle(.tertiary)
                }
                Text(board.displayId(of: task) ?? task.title).font(.system(size: 12, weight: .semibold, design: board.displayId(of: task) == nil ? .default : .monospaced)).lineLimit(1)
            }
            .font(.system(size: 12.5))
        } trailing: {
            HStack(spacing: 8) {
                if let at = TaskWords.position(of: task.id, in: order) { Text(at).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit() }
                step("chevron.up", "Previous ticket", -1)
                step("chevron.down", "Next ticket", 1)
                InspectorIconButton(symbol: "link", help: "Copy link") { copyLink() }
                InspectorIconButton(symbol: "ellipsis", help: "More (x)") { _ = desk.take(KeyInput(KeyStroke("x"))) }
            }
        }
    }

    private func copyLink() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(BoardTaskPage.copyText(id: board.displayId(of: task), title: task.title), forType: .string)
    }

    private func step(_ symbol: String, _ help: String, _ by: Int) -> some View {
        let next = BoardTaskPage.neighbour(of: task.id, in: order, step: by)
        return InspectorIconButton(symbol: symbol, help: help) { if let next { onOpen(next) } }.disabled(next == nil)
    }

    private var head: some View {
        HStack(spacing: 8) {
            Text(board.displayId(of: task) ?? "Ticket").font(.system(size: 11, weight: .semibold, design: .monospaced))
            if let p = ticket?.projectRef.map({ ($0.name, $0.hue) }) ?? board.project(task.projectId).map({ ($0.name, $0.hue) }) {
                Circle().fill(Color(hex: BoardPalette.hex(p.1))).frame(width: 6, height: 6)
                Text(p.0).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            if let onOpenPage { Button { onOpenPage() } label: { Text("Open full page ⤢") }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(SettingsTheme.accent).help("Open full page (↩)") }
            InspectorIconButton(symbol: "xmark", help: "Close (esc)", action: onBack)
        }
        .frame(height: 22)
    }

    /// The inspector's first tab, Details, stands for no section: nothing is picked.
    private var onDetails: Bool { workspace.picked.map { !workspace.rail.contains($0) } ?? true }

    private var title: some View {
        Group {
            if offline == nil {
                TextField("Title", text: Binding(get: { task.title }, set: { v in store.edit(task.id) { $0.title = v } }), axis: .vertical).textFieldStyle(.plain)
            } else {
                Text(task.title)
            }
        }
        .font(.system(size: compact ? 16 : 22, weight: .bold))
    }

    // MARK: - The page

    @ViewBuilder private var pageBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            title
            if let ticket { TaskChipsRow(task: task, ticket: ticket, store: store, offline: offline) }
        }
        if let ticket {
            TaskJourneyView(steps: TaskJourney.steps(workspace.journey, column: ticket.column), summaries: Self.summaries(workspace.journey))
            statusCard(ticket)
            TicketUnmade(task: task, store: store, offline: offline, desk: desk, onBack: onBack)
            TicketConflicts(workspace: workspace, task: task)
            tabs
            section(wide: false).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            TicketUnmade(task: task, store: store, offline: offline, desk: desk, onBack: onBack)
            TicketOfflineBody(task: task, why: offline)
        }
    }

    /// The live run as its card; any other state, what it asks and the buttons that answer it.
    @ViewBuilder private func statusCard(_ ticket: MachineTicket) -> some View {
        if let card = TaskRunWords.card(ticket, workspace.detail, now: Date()), !ticket.waitingOnYou {
            TaskRunCard(card: card, desk: desk, live: runs.liveSession(for: task).map { live in { onOpenSession(live.id) } })
            if ticket.session != nil { TicketSessionButtons(desk: desk, live: nil) }
        } else {
            TicketBar(workspace: workspace, offline: offline, desk: desk)
        }
        if let activity = TaskRunWords.activity(ticket) { TaskActivityLine(activity: activity) }
    }

    // MARK: - The inspector

    /// Details, then Review at the plan's gate or Plan after it, then the design's own four with their counts.
    private var inspectorTabs: some View {
        let on = workspace.section
        let rail = workspace.rail
        let plan: [TicketSection] = rail.contains(.review) ? [.review] : rail.contains(.plan) ? [.plan] : []
        return HStack(spacing: 18) {
            Button { workspace.picked = nil } label: { InspectorTabLabel(title: "Details", on: onDetails, underline: underline) }.buttonStyle(.plain)
            ForEach(plan + [.activity, .runs, .diff, .timeline], id: \.self) { s in
                Button { workspace.pick(s) } label: { InspectorTabLabel(title: s.label, count: count(s), on: !onDetails && s == on, underline: underline) }.buttonStyle(.plain)
            }
        }
        .animation(Motion.select(reduceMotion), value: onDetails ? nil : on)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Triage's hours and labels, while some wait to be taken.
    private func suggestion(_ ticket: MachineTicket) -> some View {
        TicketSuggestionCard(ticket: ticket, names: MachineBoardMap.labelNames(workspace.source.planner), verbs: workspace.verbs, offline: offline)
    }

    @ViewBuilder private func inspectorContent(_ ticket: MachineTicket) -> some View {
        if onDetails {
            let pickers = TaskPickers(taskId: task.id, store: store)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .top), GridItem(.flexible(), alignment: .top)], alignment: .leading, spacing: 4) {
                TaskDetailCell(key: "Priority") { PriorityGlyph(priority: task.effectivePriority); Text(TaskWords.priorityLine(task)) } editor: { pickers.priority(current: task.priority, close: $0) }
                TaskDetailCell(key: "Stage") { Text(TaskPropertiesRail.stage(task, ticket)) } editor: { pickers.stage(current: BoardLogic.stage(of: task), close: $0) }
                TaskDetailCell(key: "Kind") { Text(TaskChipsRow.kind(task, ticket) ?? "Task") } editor: { pickers.kind(current: task.kind, close: $0) }
                if let type = TaskChipsRow.type(ticket) { VStack(alignment: .leading, spacing: 1) {
                    Text("Type").font(.system(size: 10.5)).foregroundStyle(.secondary)
                    Text(type).font(.system(size: 12.5)).lineLimit(1)
                }.padding(.horizontal, 8).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading) }
                TaskDetailCell(key: "Labels") {
                    if ticket.labelRefs.isEmpty && task.labels.isEmpty { Text("None").foregroundStyle(.tertiary) }
                    ForEach(ticket.labelRefs.isEmpty ? task.labels : ticket.labelRefs.map(\.name), id: \.self) { TaskTag(text: $0) }
                } editor: { TaskLabelsEditor(task: task, store: store, close: $0) }
                TaskDetailCell(key: "Estimate") { Text(TaskWords.estimateLine(estimate: task.estimateMinutes, actualSeconds: task.actualSeconds) ?? "None") } editor: { pickers.estimate(current: task.estimateMinutes, actualSeconds: task.actualSeconds, close: $0) }
                TaskDetailCell(key: "Planned") { Text(TaskWords.plannedLine(day: task.day, start: task.startMinute, estimate: nil, today: store.today) ?? "Not planned") } editor: { pickers.planned(task, close: $0) }
                TaskDetailCell(key: "Runs on") { Text(TaskPropertiesRail.runsOn(ticket, workspace.detail, stage: BoardLogic.stage(of: task).name) ?? "Not yet") } editor: { _ in EmptyView() }
                TaskDetailCell(key: "Jira") { Text(ticket.card.jira?.key ?? "None") } editor: { _ in EmptyView() }
            }
            TaskBodySections(ticket: ticket, detail: workspace.detail, task: task, store: store, readOnly: offline != nil, compact: true, editRequest: editRequest).padding(.horizontal, 8).padding(.top, 8)
            suggestion(ticket).padding(.horizontal, 8)
        } else {
            switch workspace.section {
            case .review, .plan:
                if let page = PlanPage(ticket, workspace.detail) { TicketPlanView(page: page, record: ticket.card.record, review: workspace.section == .review).padding(.horizontal, 8) } else { TicketNote("No plan yet.").padding(.horizontal, 8) }
            case .activity: TaskActivityList(timeline: workspace.journey, problem: workspace.timelineProblem).padding(.horizontal, 8)
            case .runs: TicketRunsView(runs: workspace.detail?.runs ?? [], row: workspace.row) { workspace.row = $0 }
            case .diff: TicketDiffView(diff: workspace.diff, patch: workspace.patch, file: workspace.file) { workspace.show(file: $0) }
            case .timeline: TaskInspectorTimeline(timeline: workspace.timeline, view: Bindable(workspace).timelineMode, problem: workspace.timelineProblem, onOpenPage: onOpenPage)
            default: EmptyView()
            }
        }
    }

    // MARK: - Tabs

    private var tabs: some View {
        // With their digits while the strip has room; without, rather than push a count off the edge; past that it scrolls.
        ViewThatFits(in: .horizontal) {
            tabRow(keys: true)
            tabRow(keys: false)
            ScrollView(.horizontal, showsIndicators: false) { tabRow(keys: false) }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
    }

    private func tabRow(keys: Bool) -> some View {
        let rail = workspace.rail, on = workspace.section
        return HStack(spacing: keys ? 14 : 18) {
            ForEach(Array(rail.enumerated()), id: \.element) { i, s in
                Button { workspace.pick(s) } label: {
                    HStack(spacing: 4) {
                        if keys, i < 9 { TabDigit(digit: i + 1) }
                        InspectorTabLabel(title: s.label, count: count(s), dot: dot(s), on: s == on, underline: underline)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .fixedSize()
        .animation(Motion.select(reduceMotion), value: on)
    }

    private func count(_ s: TicketSection) -> Int? {
        let n: Int = switch s {
        case .runs: workspace.detail?.runs.count ?? 0
        case .diff: workspace.diff?.files.count ?? 0
        case .evidence: workspace.detail?.artifacts.count ?? 0
        case .detail: compact ? 0 : max(ticket?.commentCount ?? 0, task.comments.filter { $0.kind != .status }.count)
        case .activity: compact ? workspace.detail?.events.count ?? 0 : 0
        case .tests: workspace.detail?.tests?.cases.count ?? 0
        case .result: ticket.map { ResultPage($0, workspace.detail).findings.count } ?? 0
        case .question: ticket.map { QuestionPage($0, workspace.detail).questions.count } ?? 0
        default: 0
        }
        return n > 0 ? n : nil
    }

    private func dot(_ s: TicketSection) -> Color? {
        switch s {
        case .review, .question: ticket?.waitingOnYou == true ? Color(hex: BotState.approval.hex) : nil
        case .stopped: Color(hex: BotState.error.hex)
        case .tests: workspace.detail?.tests?.totals.failed ?? 0 > 0 ? Color(hex: BotState.error.hex) : nil
        default: nil
        }
    }

    @ViewBuilder private func section(wide: Bool) -> some View {
        if let ticket {
            let reading = workspace.detail == nil && workspace.problem == nil && ![.detail, .question, .stopped, .timeline].contains(workspace.section)
            if reading { TicketNote("Reading…") }
            else if let problem = workspace.problem, workspace.detail == nil, workspace.section != .detail { TicketNote(problem) }
            switch workspace.section {
            case .detail:
                // The ticket's own text: the description, its criteria and subtasks, and what triage suggests; its comments at the foot.
                VStack(alignment: .leading, spacing: 14) {
                    TaskBodySections(ticket: ticket, detail: workspace.detail, task: task, store: store, readOnly: offline != nil, editRequest: editRequest, pendingEdit: $pendingEdit)
                    suggestion(ticket)
                    TaskCommentsList(comments: task.comments.filter { $0.kind != .status })
                    commentBox(ticket)
                }
            case .activity:
                TaskActivityList(timeline: workspace.journey, problem: workspace.timelineProblem)
                commentBox(ticket)
            case .runs: TicketRunsView(runs: workspace.detail?.runs ?? [], row: workspace.row) { workspace.row = $0 }
            case .diff: TicketDiffView(diff: workspace.diff, patch: workspace.patch, file: workspace.file) { workspace.show(file: $0) }
            case .timeline: TaskTimelineBody(timeline: workspace.timeline, view: Bindable(workspace).timelineMode, problem: workspace.timelineProblem)
            case .review, .plan:
                if let page = PlanPage(ticket, workspace.detail) { TicketPlanView(page: page, record: ticket.card.record, review: workspace.section == .review, wide: wide) } else { TicketNote("No plan yet: triage and the planner write one once the ticket starts.") }
            case .design: if let page = workspace.detail.flatMap(DesignPage.init) { TicketDesignView(page: page, row: workspace.row, canWaive: offline == nil) { f, kind in ask(workspace.verbs.waive(ticket, f, kind)) } }
            case .stopped: TicketStoppedView(page: StoppedPage(ticket, workspace.detail))
            case .result:
                ScrollViewReader { proxy in
                    VStack(alignment: .leading, spacing: 18) {
                        let page = ResultPage(ticket, workspace.detail)
                        if wide {
                            TaskResultWide(what: page.what, why: page.why, files: workspace.diff?.files ?? [], pr: workspace.pr, local: workspace.detail?.pr,
                                           findings: page.review.map(ReviewWords.findings) ?? [:], onFindings: { path in withAnimation { proxy.scrollTo(TicketReviewDraft.anchor(path), anchor: .top) } })
                        }
                        TicketResultView(page: page, workspace: workspace, canEditReview: offline == nil && TicketWords.postsReview(ticket), onDismiss: { ask(workspace.verbs.dismiss(ticket, $0)) }, canDismiss: offline == nil && ticket.state == "awaiting_ship")
                    }
                }
            case .question: TicketQuestionView(page: QuestionPage(ticket, workspace.detail), answers: Bindable(workspace).answers, canAnswer: offline == nil && ticket.action("answer")?.allowed == true) { workspace.sendAnswers() }
            case .tests:
                // The cards first (each layer's passes, coverage, mutation), then the plan's scenarios under their criteria with verifying's verdicts.
                let cases = TestsPage(ticket, workspace.detail)
                VStack(alignment: .leading, spacing: 16) {
                    if let tests = workspace.detail?.tests {
                        if wide { TaskTestsWide(tests: tests, scenarios: cases == nil) } else { TaskTestsView(tests: tests, cases: cases == nil) }
                    }
                    if let cases { TicketCasesView(page: cases) }
                }
            case .evidence where wide:
                TaskEvidenceWide(evidence: ticket.card.evidence, artifacts: workspace.detail?.artifacts ?? [], summary: ticket.evidenceSummary, canRate: offline == nil && ticket.card.evidence != nil,
                                 onRate: { $0 ? workspace.verbs.rate(ticket, useful: true) : ask(workspace.verbs.notUseful(ticket)) }, onOpen: openArtifact)
            case .evidence: TicketEvidenceView(evidence: ticket.card.evidence, artifacts: workspace.detail?.artifacts ?? [], row: workspace.row, canRate: offline == nil && ticket.card.evidence != nil,
                                               onRate: { $0 ? workspace.verbs.rate(ticket, useful: true) : ask(workspace.verbs.notUseful(ticket)) }, onOpen: openArtifact)
            case .pr: TaskPRView(read: workspace.pr, local: workspace.detail?.pr, ship: workspace.detail?.ship, session: ticket.session, problem: workspace.prProblem) { openURL($0) }
            case .engines where wide:
                TaskEnginesWide(uses: workspace.detail?.engines ?? [], page: EnginesPage(ticket, workspace.detail, packs: workspace.packs, engines: workspace.engines), runs: workspace.detail?.runs ?? [], packs: workspace.packs,
                                spent: workspace.detail?.spentUsd ?? ticket.spentUsd, ceiling: ticket.ceilingUsd) { ask(workspace.verbs.engine(ticket, $0)) }
            case .engines: TaskEnginesView(uses: workspace.detail?.engines ?? [], page: EnginesPage(ticket, workspace.detail, packs: workspace.packs, engines: workspace.engines), row: workspace.row) { ask(workspace.verbs.engine(ticket, $0)) }
            }
        }
    }

    private func commentBox(_ ticket: MachineTicket) -> some View {
        TaskCommentBox(text: Bindable(workspace).comment, canComment: offline == nil, toAgent: ticket.execution == .session, onSend: comment, focus: $commenting)
    }

    private func ask(_ prompt: KeyPrompt?) { if let prompt { desk.ask(prompt) } }

    private func comment() {
        let text = workspace.comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        store.comment(on: task.id, BoardComment(author: .you, body: text))
        workspace.comment = ""
    }

    /// A file of the machine's is read with Luna's own token, so it opens once Luna has it, never by a link.
    private func openArtifact(_ artifact: TicketArtifact) { Task { await workspace.open(artifact, refuse: { store.refuse($0) }) } }

    // MARK: - Keys

    private var gateFacts: TicketKeyFacts { TicketKeyFacts.of(task, workspace: workspace, board: board, runs: runs, onBoard: false) }

    private var pageFacts: TicketPageKeys.Facts {
        TicketPageKeys.Facts(ticket: gateFacts, section: workspace.section.rawValue, sections: workspace.rail.count, hasRows: workspace.rows > 0, hasReferences: !workspace.references.isEmpty, onReference: workspace.reference != nil,
                             canEdit: ticket != nil, engines: ticket.map { EnginesPage.canPick(EnginesPage($0, workspace.detail, packs: workspace.packs, engines: workspace.engines).rows) } ?? false, merged: ticket?.card.mergedInto != nil, hasEvidence: ticket?.card.evidence != nil)
    }

    /// The gate's surface, after the page's own.
    nonisolated static let gatePart = 1

    private var source: KeySource {
        KeySource([
            .surface(TicketPageKeys.self, facts: { pageFacts }, run: run, prompt: prompt),
            .surface(TicketGateKeys.self, facts: { gateFacts }, run: { action, _ in runGate(action) }, prompt: { action in ticket.flatMap { workspace.verbs.prompt(action, $0, detail: workspace.detail) } }),
        ], commands: TicketCommands(verbs: workspace.verbs, ticket: { workspace.ticket }, detail: { workspace.detail }, store: store, onOpen: onOpen, help: {}).commands)
    }

    private func runGate(_ action: TicketGateKeys.Action) {
        guard let ticket else { return }
        switch action {
        case .answer: workspace.pick(.question)
        case .pull: openPR()
        case .run: if let s = runs.liveSession(for: task) { onOpenSession(s.id) } else { workspace.pick(.runs) }
        case .startHere: runs.startHere(task.id)
        case .openGate, .openExcuse: workspace.picked = nil
        default: workspace.verbs.run(action, ticket)
        }
    }

    private func openPR() {
        let url = workspace.detail?.ship?.pr.flatMap { URL(string: $0.url) } ?? task.pullRequest?.url
        if let url { openURL(url) }
    }

    private func prompt(_ action: TicketPageKeys.Action) -> KeyPrompt? {
        guard let ticket else { return nil }
        switch action {
        case .ship: return workspace.verbs.prompt(.ship, ticket, detail: workspace.detail)
        case .engine:
            let rows = EnginesPage(ticket, workspace.detail, packs: workspace.packs, engines: workspace.engines).rows
            return (rows.indices.contains(workspace.row) && workspace.section == .engines ? rows[workspace.row] : rows.first { !$0.isFixed }).map { workspace.verbs.engine(ticket, $0) }
        case .undoDuplicate: return workspace.verbs.undoDuplicate(ticket)
        case .notUseful: return workspace.verbs.notUseful(ticket)
        default: return nil
        }
    }

    private func run(_ action: TicketPageKeys.Action, _ stroke: KeyStroke) {
        guard let ticket else { if action == .close { onBack() }; return }
        switch action {
        case .section: if let n = stroke.digit, let s = TicketSection.digit(n, in: workspace.rail) { workspace.pick(s) }
        case .nextSection: workspace.step(1)
        case .previousSection: workspace.step(-1)
        case .down, .lineDown: workspace.row = min(max(0, workspace.rows - 1), workspace.row + 1); follow()
        case .up, .lineUp: workspace.row = max(0, workspace.row - 1); follow()
        case .first: workspace.row = 0
        case .last: workspace.row = max(0, workspace.rows - 1)
        case .halfDown: workspace.row = min(max(0, workspace.rows - 1), workspace.row + 8)
        case .halfUp: workspace.row = max(0, workspace.row - 8)
        case .open: if let reference = workspace.reference { open(reference) } else { openRow(ticket) }
        case .references: workspace.nextReference()
        case .fold: workspace.foldsReferences.toggle()
        // Which one is typed; the command asks before it ends this one.
        case .duplicate: desk.openPalette(text: "dup ")
        case .edit:
            // The description is on the Detail tab: go there first, then ask its editor to open once it is on screen.
            if !compact {
                if workspace.section == .detail { editRequest += 1 }
                else { pendingEdit = true; workspace.pick(.detail) }
            }
        case .comment: if compact { commenting = true } else { workspace.pick(.detail); commenting = true }
        case .issue: if let url = TicketKeyFacts.issue(ticket) { openURL(url) }
        case .useful: workspace.verbs.rate(ticket, useful: true)
        case .close: onBack()
        case .ship, .engine, .undoDuplicate, .notUseful: break
        }
    }

    private func open(_ reference: TicketReference) {
        if let url = reference.url { openURL(url) } else if let id = reference.ticket.flatMap(UUID.init(uuidString:)) { onOpen(id) }
    }

    private func follow() {
        if workspace.section == .diff, let files = workspace.diff?.files, files.indices.contains(workspace.row) { workspace.show(file: files[workspace.row].path) }
    }

    private func openRow(_ ticket: MachineTicket) {
        switch workspace.section {
        case .evidence: if let a = workspace.detail?.artifacts, a.indices.contains(workspace.row) { openArtifact(a[workspace.row]) }
        case .engines:
            let rows = EnginesPage(ticket, workspace.detail, packs: workspace.packs, engines: workspace.engines).rows
            if rows.indices.contains(workspace.row), !rows[workspace.row].isFixed { ask(workspace.verbs.engine(ticket, rows[workspace.row])) }
        default: break
        }
    }
}
