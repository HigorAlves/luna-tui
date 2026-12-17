import SwiftUI
import LunaDesign
import AppKit

/// What the sheet collects. Title is the only thing it insists on.
struct NewTaskDraft: Identifiable, Equatable {
    var id = UUID()
    var title = ""
    var brief = ""
    var acceptance: [String] = []
    var subtasks: [String] = []
    var project: UUID? = nil
    var labels = ""
    var estimate: Int? = nil
    var day: String? = nil
    var startMinute: Int? = nil
    var hasDue = false
    var due = Date().addingTimeInterval(86400)
    var kind: BoardTaskKind = .task
    var priority: BoardPriority = .none
    var agent: AgentKind = .claudeCode
    var model: String? = nil
    var mode: String? = nil
    var effort: String? = nil
    var createMore = false
}

/// New task, as the Luna UI Study's board page draws it: one sheet in the
/// task page's look. The breadcrumb and "Lands in Intake" (a new card always
/// starts there), From a template; a title that reads Quick Capture's tokens
/// into their chips; the chips (priority, project, type, estimate, planned,
/// due, labels), each opening the board's own list; Description, Acceptance
/// criteria and Subtasks; the agent's row for a project that runs one; and
/// Create, or Create and triage (your click: it goes to Triage and Triage's
/// prompt starts).
struct NewTaskSheet: View {
    @Environment(HarnessCatalog.self) private var catalog
    @Environment(AgentCatalog.self) private var agents
    let board: Board
    @State var draft: NewTaskDraft
    /// The draft, and whether to triage it at once.
    let onCreate: (NewTaskDraft, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(BoardStore.self) private var store
    @FocusState private var titleFocused: Bool
    @State private var newCriterion = ""
    @State private var newSubtask = ""
    @State private var writing = false
    @State private var proposal: [String]?
    @State private var writeError: String?

    /// "ui, composer ,ui" → ["ui", "composer"].
    nonisolated static func labels(from text: String) -> [String] {
        var seen: Set<String> = [], out: [String] = []
        for raw in text.split(separator: ",") {
            let l = raw.trimmingCharacters(in: .whitespaces).lowercased()
            if !l.isEmpty, seen.insert(l).inserted { out.append(l) }
        }
        return out
    }

    /// One line per check.
    nonisolated static func checklist(from text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .map { $0.hasPrefix("- ") ? String($0.dropFirst(2)) : $0 }
    }

    /// The title's tokens as the chips it shows while you type: "#hooks", "!1", "=3h", in the order typed.
    nonisolated static func tokens(_ title: String, board: Board) -> [String] {
        CaptureParser.parse(title, labels: board.labels.map(\.name), projects: board.projects.map(\.name)).tokens.sorted { $0.range.lowerBound < $1.range.lowerBound }.map(\.text)
    }

    nonisolated static func canCreate(_ d: NewTaskDraft) -> Bool { !d.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The title's Quick Capture tokens into the draft's fields: `#label @project =45m !1 tomorrow`.
    /// Only what a token names changes; the title keeps the tokens until you create.
    nonisolated static func reading(_ d: NewTaskDraft, board: Board, now: Date = Date()) -> NewTaskDraft {
        let p = CaptureParser.parse(d.title, labels: board.labels.map(\.name), projects: board.projects.map(\.name), now: now)
        guard !p.tokens.isEmpty else { return d }
        var out = d
        if !p.labels.isEmpty {
            out.labels = labels(from: ([labels(from: d.labels).joined(separator: ", ")] + p.labels).joined(separator: ", ")).joined(separator: ", ")
        }
        if let name = p.project, let id = board.projects.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?.id { out.project = id }
        if let e = p.estimateMinutes { out.estimate = e }
        if let day = p.day { out.day = day }
        if let m = p.startMinute { out.startMinute = m }
        if let pr = p.priority { out.priority = pr }
        return out
    }

    /// The title as it is kept: the tokens out of it.
    nonisolated static func keptTitle(_ d: NewTaskDraft, board: Board) -> String {
        let p = CaptureParser.parse(d.title, labels: board.labels.map(\.name), projects: board.projects.map(\.name))
        let t = p.title.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? d.title.trimmingCharacters(in: .whitespaces) : t
    }

    /// Create and triage shows for a project whose tickets can start here and that doesn't skip Triage.
    @MainActor static func canTriage(_ d: NewTaskDraft, board: Board) -> Bool {
        CreateAndTriage.blocker(project: d.project, board: board) == nil
    }

    private var project: BoardProject? { board.project(draft.project) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            title
            chips.padding(.horizontal, 18).padding(.top, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    description
                    criteria
                    subtasks
                }
                .padding(.horizontal, 18).padding(.vertical, 16)
            }
            .frame(minHeight: 200, maxHeight: 360)
            if project != nil { agentRow.padding(.horizontal, 18).padding(.bottom, 14) }
            footer
        }
        .frame(width: 680)
        .background(WindowChrome.raised)
        .onAppear {
            titleFocused = true
            followProject()
        }
        .onChange(of: draft.title) { _, _ in draft = Self.reading(draft, board: board) }
        .onChange(of: draft.project) { _, _ in followProject() }
    }

    // MARK: - Pieces

    private var header: some View {
        TaskSheetHeader(page: "New task", close: { dismiss() }) {
            if let project {
                Circle().fill(Color(hex: BoardPalette.hex(project.hue))).frame(width: 6, height: 6)
                Text(project.name)
            } else {
                Text("No project")
            }
        } trailing: {
            LandsInIntake()
            if board.settings.templates, !board.templates.isEmpty {
                TaskSheetRule()
                TemplateLink { close in
                    PopoverList(title: "Templates", rows: board.templates.map { PopoverListRow(id: $0.id.uuidString, title: $0.title,
                                                                                              detail: $0.estimateMinutes.map { BoardLogic.duration(minutes: $0) }) },
                                chosen: nil, width: 280) { id in
                        if let tpl = board.templates.first(where: { $0.id.uuidString == id }) { use(tpl) }
                        close()
                    }
                }
            }
        }
    }

    private var title: some View {
        TaskSheetTitle(prompt: "Task title", text: $draft.title, focused: $titleFocused, tokens: Self.tokens(draft.title, board: board), onSubmit: { create(triage: false) }) {
            HStack(spacing: 0) {
                Text("Quick capture works here: ")
                Text("#label @project =45m !1 tomorrow").font(.system(size: 11.5, design: .monospaced))
                Text(", each token fills its chip.")
            }
        }
    }

    private var chips: some View {
        WrapLayout(spacing: 6) {
            PriorityFieldChip(priority: $draft.priority)
            ProjectFieldChip(project: $draft.project, board: board)
            KindFieldChip(kind: $draft.kind)
            EstimateFieldChip(estimate: $draft.estimate)
            TaskFieldChip(height: 26, help: "The day you'll work on it") {
                Image(systemName: "calendar").font(.system(size: 11)).foregroundStyle(.secondary)
                Text(TaskWords.plannedLine(day: draft.day, start: draft.startMinute, estimate: nil, today: store.today) ?? "Not planned")
                    .foregroundStyle(draft.day == nil ? .secondary : .primary)
            } editor: { close in
                PopoverList(title: "Planned", rows: Self.dayRows(today: store.today), chosen: draft.day ?? "none", width: 220) { id in
                    draft.day = id == "none" ? nil : id
                    if draft.day == nil { draft.startMinute = nil }
                    close()
                }
            }
            if board.settings.dueDates {
                DueFieldChip(text: draft.hasDue ? "Due " + (TaskWords.plannedLine(day: BoardLogic.dayKey(draft.due), start: nil, estimate: nil,
                                                                                  today: store.today) ?? "") : "Due",
                             set: draft.hasDue, today: store.today, chosen: draft.hasDue ? TaskWords.dueRow(draft.due) : "none") { id in
                    if id == "none" { draft.hasDue = false } else if let d = TaskWords.dueDate(day: id) { draft.due = d; draft.hasDue = true }
                }
            }
            LabelsFieldChip(labels: Binding(get: { Self.labels(from: draft.labels) }, set: { draft.labels = $0.joined(separator: ", ") }))
        }
    }

    /// Not planned, Today, Tomorrow and the next five days.
    nonisolated static func dayRows(today: String) -> [PopoverListRow] {
        [PopoverListRow(id: "none", title: "Not planned")] + (0..<7).map { n in
            let d = BoardLogic.day(today, plus: n)
            return PopoverListRow(id: d, title: TaskWords.plannedLine(day: d, start: nil, estimate: nil, today: today) ?? d)
        }
    }

    private var description: some View {
        TaskSheetDescription(text: $draft.brief, caption: "Markdown · the agent's brief")
    }

    private var criteria: some View {
        VStack(alignment: .leading, spacing: 6) {
            TaskHeading(title: "Acceptance criteria", count: draft.acceptance.isEmpty ? nil : "\(draft.acceptance.count)") {
                if writing {
                    ProgressView().controlSize(.mini)
                } else if proposal == nil {
                    Button("Write them from the description") { write() }
                        .buttonStyle(.plain).font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
                        .disabled(draft.brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .help("Apple Intelligence writes them from the title and description, on your Mac; you keep or discard")
                }
            }
            ForEach(Array(draft.acceptance.enumerated()), id: \.offset) { i, c in
                listRow(c) { draft.acceptance.remove(at: i) }
            }
            addRow("Add a criterion", text: $newCriterion) { draft.acceptance.append($0) }
            if let proposal {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(proposal, id: \.self) { p in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "sparkles").font(.system(size: 10)).foregroundStyle(.secondary).frame(width: 15)
                            Text(p).font(.system(size: 12.5)).foregroundStyle(.secondary)
                        }
                    }
                    HStack {
                        Button("Keep") { draft.acceptance += proposal; self.proposal = nil }.buttonStyle(InspectorButtonStyle(tone: .primary, height: 24))
                        Button("Discard") { self.proposal = nil }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 24))
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            if let writeError { Text(writeError).font(.system(size: 11)).foregroundStyle(InspectorInk.approval) }
        }
    }

    private var subtasks: some View {
        VStack(alignment: .leading, spacing: 6) {
            TaskHeading(title: "Subtasks", count: draft.subtasks.isEmpty ? nil : "\(draft.subtasks.count)")
            ForEach(Array(draft.subtasks.enumerated()), id: \.offset) { i, s in
                listRow(s) { draft.subtasks.remove(at: i) }
            }
            addRow("Add a subtask", text: $newSubtask) { draft.subtasks.append($0) }
        }
    }

    private func listRow(_ text: String, remove: @escaping () -> Void) -> some View {
        DraftRow(text: text, remove: remove)
    }

    private func addRow(_ prompt: String, text: Binding<String>, add: @escaping (String) -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "plus").font(.system(size: 10)).foregroundStyle(.tertiary).frame(width: 15)
            TextField(prompt, text: text).textFieldStyle(.plain).font(.system(size: 12.5))
                .onSubmit {
                    let t = text.wrappedValue.trimmingCharacters(in: .whitespaces)
                    guard !t.isEmpty else { return }
                    add(t); text.wrappedValue = ""
                }
        }
    }

    /// The run's settings, for a project that runs an agent: the harness and the model, effort and mode a Start would use.
    @ViewBuilder private var agentRow: some View {
        let recipe = catalog.recipe(project?.harnessId, user: board.harnesses)
        let models = agents.models(for: draft.agent)
        HStack(spacing: 8) {
            Image(systemName: "sparkle").font(.system(size: 11)).foregroundStyle(.secondary)
            Text(recipe.agent.kind.displayName).font(.system(size: 12))
            Text("·").foregroundStyle(.tertiary)
            TaskFieldChip(height: 24, help: "Model") {
                Text(AgentComposer.modelChip(chosen: draft.model, reported: nil, models: models))
            } editor: { close in
                PopoverList(title: "Model", rows: [PopoverListRow(id: "project", title: "The project's")]
                            + models.filter { $0.id != "default" }.map { PopoverListRow(id: $0.id, title: $0.label, detail: $0.description) },
                            chosen: draft.model ?? "project", width: 280) { id in
                    draft.model = id == "project" ? nil : id
                    close()
                }
            }
            TaskFieldChip(height: 24, help: "Effort") {
                Text(AgentComposer.effortChip(draft.agent, effort: draft.effort))
            } editor: { close in
                PopoverList(title: "Effort", rows: AgentComposer.efforts(draft.agent).map { PopoverListRow(id: $0.id, title: $0.label, detail: $0.detail) },
                            chosen: draft.effort ?? "default", width: 280) { id in
                    draft.effort = id == "default" ? nil : id
                    close()
                }
            }
            TaskFieldChip(height: 24, help: "Mode") {
                Text(AgentComposer.modeChip(draft.agent, mode: draft.mode ?? AgentComposer.modes(draft.agent)[0].id))
            } editor: { close in
                PopoverList(title: "Mode", rows: AgentComposer.modes(draft.agent).map { PopoverListRow(id: $0.id, title: $0.label, detail: $0.detail) },
                            chosen: draft.mode ?? AgentComposer.modes(draft.agent)[0].id, width: 280) { id in
                    draft.mode = id
                    close()
                }
            }
            Spacer(minLength: 6)
            if let project, store.folder(of: project.id) == nil {
                Text("Pick its folder to run an agent").font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                Text(recipe.source == .builtIn ? "The project's harness" : recipe.name).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
    }

    private var footer: some View {
        TaskSheetFooter(cancel: { dismiss() },
                        secondary: Self.canTriage(draft, board: board)
                            ? TaskSheetAction(title: "Create and triage", keys: "⌘⇧↩", enabled: Self.canCreate(draft), help: CreateAndTriage.help) {
                                create(triage: true)
                            } : nil,
                        primary: TaskSheetAction(title: "Create", keys: "⌘↩", enabled: Self.canCreate(draft)) { create(triage: false) }) {
            Toggle("Create more", isOn: $draft.createMore).toggleStyle(.switch).controlSize(.mini).tint(SettingsTheme.accent)
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .help("Keep the sheet open for the next one, with its project and priority")
        }
    }

    // MARK: - Doing

    private func followProject() {
        if let p = project { draft.agent = catalog.recipe(p.harnessId, user: board.harnesses).agent.kind }
    }

    private func use(_ tpl: BoardTemplate) {
        draft.title = tpl.title
        draft.brief = tpl.brief
        draft.estimate = tpl.estimateMinutes ?? draft.estimate
        if tpl.priority != .none { draft.priority = tpl.priority }
        if !tpl.labels.isEmpty { draft.labels = tpl.labels.joined(separator: ", ") }
        if !tpl.subtasks.isEmpty { draft.subtasks = tpl.subtasks }
        if let p = tpl.projectId { draft.project = p }
    }

    private func write() {
        let brief = draft.brief.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !brief.isEmpty else { return }
        writing = true; writeError = nil
        let task = BoardTask(number: 0, title: Self.keptTitle(draft, board: board), brief: brief, columnId: BoardStage.intake.rawValue, order: 0)
        Task { @MainActor in
            defer { writing = false }
            do {
                let items = try await AcceptanceWriter.generate(for: task, folder: nil) { _ in }
                if items.isEmpty { writeError = "Apple Intelligence had nothing to suggest. Try a fuller description." } else { proposal = items }
            } catch {
                writeError = error.localizedDescription
            }
        }
    }

    private func create(triage: Bool) {
        guard Self.canCreate(draft) else { return }
        var made = Self.reading(draft, board: board)
        made.title = Self.keptTitle(draft, board: board)
        onCreate(made, triage && Self.canTriage(made, board: board))
        if draft.createMore {
            // The next one keeps its project, priority and agent; the rest starts over.
            let keep = draft
            draft = NewTaskDraft(project: keep.project, kind: keep.kind, priority: keep.priority, agent: keep.agent,
                                 model: keep.model, mode: keep.mode, effort: keep.effort, createMore: true)
            proposal = nil
            titleFocused = true
        } else {
            dismiss()
        }
    }
}

/// A criterion or subtask not yet made: an open box, its words, and Remove on hover.
private struct DraftRow: View {
    let text: String
    let remove: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.primary.opacity(0.25), lineWidth: 1.5)
                .frame(width: 15, height: 15)
            Text(text).font(.system(size: 12.5))
            Spacer()
            InspectorIconButton(symbol: "minus.circle", help: "Remove") { remove() }
                .opacity(hovered ? 1 : 0)
                .accessibilityHidden(!hovered)
        }
        .onHover { hovered = $0 }
    }
}
