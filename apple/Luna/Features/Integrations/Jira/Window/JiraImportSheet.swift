import SwiftUI
import LunaDesign
import AppKit

/// The words Import is said in: the inspector's button, the row's chip, the
/// sheet's lines and its foot.
enum JiraImportWords {
    nonisolated static let button = "Import…"
    nonisolated static let rowChip = "Import"
    nonisolated static let confirm = "Import"
    nonisolated static let triage = "Import and triage"
    nonisolated static let help = "Make a ticket in Intake from the issue, with what Jira holds; you see it first"
    nonisolated static let page = "Import"
    nonisolated static let caption = "From the issue as Jira has it. Edit anything before it lands; nothing here changes the issue."
    nonisolated static let descriptionCaption = "Markdown · from the issue, the tick boxes taken out"
    nonisolated static let criteriaCaption = "From the description's tick boxes"
    nonisolated static let contextTitle = "Context from the comments"
    nonisolated static let proposalNote = "Kept, it ends the description as “Context from Jira comments”. Edit it first if you like."
    nonisolated static let keptLine = "Context from Jira comments · kept"
    nonisolated static let engineFooter = "Settings → Assistant sets the default"

    nonisolated static func linked(_ key: String) -> String { "Linked to \(key)" }

    /// The machine's answer: "LUNA-52 is in Intake, linked to PLAT-412."; an issue already on the board says so.
    nonisolated static func done(_ made: JiraImported, key: String) -> String {
        let ref = made.name ?? "The ticket"
        guard made.created else { return "\(key) is already on the board; that ticket is as it was." }
        let triage = made.started ? ", started" : ""
        return "\(ref) is in \(made.column ?? "Intake")\(triage), linked to \(key)."
    }

    /// The line before Summarize, honest about where the comments go.
    nonisolated static func idleLine(_ engine: AssistantEngine) -> String {
        let lead = "Only what helps the work: decisions, constraints, repro steps, links."
        return engine.isApple ? "\(lead) Read on this Mac when you press it; nothing leaves it."
                              : "\(lead) The comments go to \(JiraDigestEngines.name(engine)) only when you press it."
    }

    /// "Reading 4 comments on this Mac…", "Reading 4 comments with Claude…".
    nonisolated static func workingLine(_ count: Int, engine: AssistantEngine) -> String {
        "Reading \(count) comment\(count == 1 ? "" : "s") \(engine.isApple ? "on this Mac" : "with \(JiraDigestEngines.name(engine))")…"
    }

    /// "Suggested · Apple Intelligence, on this Mac", "Suggested · Claude, via your subscription".
    nonisolated static func suggested(_ engine: AssistantEngine, accounts: AssistantAccounts) -> String {
        "Suggested · \(JiraDigestEngines.name(engine)), \(JiraDigestEngines.whereItRuns(engine, accounts: accounts))"
    }

    /// "from 4 comments".
    nonisolated static func from(_ count: Int) -> String { "from \(count) comment\(count == 1 ? "" : "s")" }

    /// The due chip: "Due today 23:59" (red), "Due yesterday 23:59" (red),
    /// "Due tomorrow 23:59", "Due Wed 23:59", "Due Nov 14"; "Due" with none.
    /// The day and the time are the account's zone's, where Jira's day ends.
    nonisolated static func due(_ due: Date?, now: Date, timeZone: String?) -> JiraDue {
        guard let due else { return JiraDue(text: "Due", tone: .plain) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone.flatMap(TimeZone.init(identifier:)) ?? .current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: due)).day ?? 0
        func format(_ pattern: String) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = calendar.timeZone
            f.dateFormat = pattern
            return f.string(from: due)
        }
        let time = format("HH:mm")
        switch days {
        case 0: return JiraDue(text: "Due today \(time)", tone: .today)
        case -1: return JiraDue(text: "Due yesterday \(time)", tone: .overdue)
        case ..<0: return JiraDue(text: "Due \(format("MMM d"))", tone: .overdue)
        case 1: return JiraDue(text: "Due tomorrow \(time)", tone: .plain)
        case 2...6: return JiraDue(text: "Due \(format("EEE")) \(time)", tone: .plain)
        default: return JiraDue(text: "Due \(format("MMM d"))", tone: .plain)
        }
    }

    /// The day Due's list picks for `due`: its day in the account's zone.
    nonisolated static func dueRow(_ due: Date?, timeZone: String?) -> String {
        guard let due else { return "none" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone.flatMap(TimeZone.init(identifier:)) ?? .current
        return BoardLogic.dayKey(due, calendar: calendar)
    }
}

/// Import, as the Jira study's Import artboard draws it in New task's
/// language (`TaskSheetParts`): the issue's key › Import, Lands in Intake and
/// Open in Jira; the title and chips (priority, project, type, estimate, due,
/// labels), each opening the board's list; the description without its tick
/// boxes, the tick boxes as acceptance criteria; and, when the issue has
/// comments and the board's suggestions are on, context from the comments on
/// the user's Summarize, shown first and kept only on Keep. Import makes the
/// ticket in Intake, linked; Import and triage (⌘⇧↩) also moves it to Triage
/// and starts Triage's prompt, as New task's Create and triage. The foot then
/// says where it is, with Done and Open ticket.
struct JiraImportSheet: View {
    @State private var model: JiraIssueImport
    let onDone: () -> Void
    var onOpenTicket: (UUID) -> Void
    @Environment(BoardStore.self) private var store
    @Environment(JiraStore.self) private var jira
    @Environment(IslandState.self) private var island
    @State private var pickingEngine = false
    @FocusState private var titleFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: JiraIssueImport, onDone: @escaping () -> Void, onOpenTicket: @escaping (UUID) -> Void = { _ in }) {
        _model = State(initialValue: model)
        self.onDone = onDone
        self.onOpenTicket = onOpenTicket
    }

    /// The ticket is made on the machine: the sheet's fields are done with.
    private var isMade: Bool { model.onMachine != nil }

    var body: some View {
        let board = store.board
        VStack(alignment: .leading, spacing: 0) {
            header
            title.disabled(isMade || model.isImporting)
            chips(board).padding(.horizontal, 18).padding(.top, 12).disabled(isMade || model.isImporting)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TaskSheetDescription(text: $model.draft.brief, prompt: "The issue has no description", caption: JiraImportWords.descriptionCaption)
                    criteria
                    // Once made, the comments have nothing left to add: the section goes, unless something was kept.
                    if model.offersDigest(suggestions: board.settings.aiSuggestions), !isMade || model.draft.context != nil { context }
                }
                .padding(.horizontal, 18).padding(.vertical, 16)
                .disabled(isMade || model.isImporting)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 460)
            .fixedSize(horizontal: false, vertical: true)
            if let made = model.onMachine { machineFoot(made) } else { foot(board) }
        }
        .frame(width: 680)
        .background(WindowChrome.raised)
        .onAppear { titleFocused = true }
        .animation(Motion.fade(reduceMotion), value: model.phase)
        .animation(Motion.fade(reduceMotion), value: model.draft.context)
    }

    // MARK: The top

    private var header: some View {
        TaskSheetHeader(page: JiraImportWords.page, close: onDone) {
            Image(systemName: "diamond").font(.system(size: 11, weight: .semibold)).foregroundStyle(JiraInk.mark)
            Text(model.issue.key).font(.system(size: 11.5, design: .monospaced))
        } trailing: {
            LandsInIntake()
            TaskSheetRule()
            Button { open(model.issue.url) } label: {
                HStack(spacing: 4) {
                    Text("Open in Jira")
                    Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                }
                .font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
            }
            .buttonStyle(.plain)
            .help(model.issue.url)
        }
    }

    private var title: some View {
        TaskSheetTitle(prompt: "Ticket title", text: $model.draft.title, focused: $titleFocused, onSubmit: { importIssue(triage: false) }) {
            Text(JiraImportWords.caption)
        }
    }

    private func chips(_ board: Board) -> some View {
        let issue = model.issue
        let due = JiraImportWords.due(model.draft.due, now: Date(), timeZone: model.timeZone)
        return WrapLayout(spacing: 6) {
            PriorityFieldChip(priority: $model.draft.priority, help: "Priority, from Jira's \(issue.priority ?? "none")")
            ProjectFieldChip(project: $model.draft.project, board: board, help: "Project: the one \(issue.projectKey) is set up for")
            EstimateFieldChip(estimate: $model.draft.estimate)
            DueFieldChip(text: due.text, set: model.draft.due != nil, urgent: due.tone != .plain, today: store.today,
                         chosen: JiraImportWords.dueRow(model.draft.due, timeZone: model.timeZone),
                         help: "Due: the issue's due day, ending 23:59 in your Jira account's time zone") { id in
                model.draft.due = id == "none" ? nil : JiraLink.endOfDay(id, timeZone: model.timeZone)
            }
            LabelsFieldChip(labels: $model.draft.labels, help: "Labels, from Jira's")
        }
    }

    // MARK: The body

    @ViewBuilder private var criteria: some View {
        if !model.draft.acceptance.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                TaskHeading(title: "Acceptance criteria", count: TaskWords.count(model.draft.acceptance)) {
                    Text(JiraImportWords.criteriaCaption).font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                ForEach($model.draft.acceptance) { $check in
                    Toggle(isOn: $check.done) { Text(check.text).fixedSize(horizontal: false, vertical: true) }
                        .toggleStyle(GreenCheckboxStyle()).font(.system(size: 12.5))
                }
            }
        }
    }

    // MARK: Context from the comments

    private var context: some View {
        VStack(alignment: .leading, spacing: 8) {
            TaskHeading(title: JiraImportWords.contextTitle, count: "\(model.issue.comments.count)") { engineChip }
            section
        }
    }

    private var engineChip: some View {
        TaskFieldChip(height: 24, help: "Who reads the comments: the Assistant's engine, or another you set up", isOpen: $pickingEngine) {
            Image(systemName: JiraDigestEngines.symbol(model.engine)).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(JiraDigestEngines.name(model.engine))
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary)
        } editor: { close in
            PopoverList(title: "Summarize with",
                        rows: JiraDigestEngines.engines.map { e in
                            PopoverListRow(id: e.rawValue, title: JiraDigestEngines.name(e),
                                           detail: JiraDigestEngines.detail(e, accounts: model.accounts, ready: model.ready,
                                                                            isDefault: e == model.defaultEngine),
                                           symbol: JiraDigestEngines.symbol(e),
                                           disabled: !JiraDigestEngines.offered(e, ready: model.ready, chosen: model.engine))
                        },
                        chosen: model.engine.rawValue, width: 300,
                        footer: AnyView(Text(JiraImportWords.engineFooter).font(.system(size: 11)).foregroundStyle(.secondary)),
                        onPick: { id in
                            if let e = AssistantEngine(rawValue: id) { model.pick(e) }
                            close()
                        }) { EmptyView() }
        }
        .disabled(model.phase == .working)
    }

    @ViewBuilder private var section: some View {
        let count = model.issue.comments.count
        switch model.section {
        case .idle:
            HStack(spacing: 10) {
                Text(JiraImportWords.idleLine(model.engine)).font(.system(size: 12.5)).foregroundStyle(GitInk.strong)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button { summarize() } label: {
                    Label(JiraCommentDigest.buttonTitle(count), systemImage: "sparkles").labelStyle(.titleAndIcon)
                }
                .buttonStyle(InspectorButtonStyle(tone: .tinted, height: 24))
                .fixedSize()
                .help(model.engine.isApple ? "Apple Intelligence reads the comments on this Mac and shows what it found; nothing is added until you Keep it"
                                           : "Sends the comments to \(JiraDigestEngines.name(model.engine)), now, and shows what it found; nothing is added until you Keep it")
            }
        case .working:
            HStack(spacing: 8) {
                WindowTypingDots(color: SettingsTheme.accent)
                Text(JiraImportWords.workingLine(count, engine: model.engine)).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        case .nothing:
            HStack(spacing: 8) {
                Image(systemName: "minus.circle").foregroundStyle(.secondary)
                Text(JiraCommentDigest.nothingLine).foregroundStyle(GitInk.strong)
                Spacer(minLength: 8)
                link("Try another engine") { pickingEngine = true }
            }
            .font(.system(size: 12))
        case .unavailable(let block):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                Text(block.line).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let action = block.action { link(action.title) { perform(action) } }
            }
            .font(.system(size: 12)).foregroundStyle(JiraInk.amberText)
        case .failed(let why):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                Text(why).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Spacer(minLength: 8)
                link("Try again") { summarize() }
            }
            .font(.system(size: 12)).foregroundStyle(InspectorInk.removed)
        case .proposed:
            suggestion
        case .kept:
            HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                Text(JiraImportWords.keptLine)
                Spacer(minLength: 8)
                link("Edit") { model.editContext() }
                Button("Remove") { model.removeContext() }.buttonStyle(.plain).foregroundStyle(InspectorInk.removed)
                    .help("Take it back out of the description")
            }
            .font(.system(size: 12)).foregroundStyle(InspectorInk.added)
        }
    }

    /// The study's lilac panel: the theme's accent at a low wash, ringed at 22 %.
    private var suggestion: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                Text(JiraImportWords.suggested(model.engine, accounts: model.accounts))
                Spacer(minLength: 8)
                Text(JiraImportWords.from(model.read)).fontWeight(.regular).foregroundStyle(.secondary)
            }
            .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(SettingsTheme.accent)
            TextField("What the comments add", text: $model.proposal, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 12.5)).lineLimit(2...12)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(WindowChrome.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
            HStack(spacing: 6) {
                Text(JiraImportWords.proposalNote).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Discard") { model.discard() }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 24))
                Button("Keep") { model.keep() }.buttonStyle(InspectorButtonStyle(tone: .tinted, height: 24))
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(SettingsTheme.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(SettingsTheme.accent.opacity(0.22)))
    }

    private func link(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.plain).foregroundStyle(SettingsTheme.accent)
    }

    // MARK: The foot

    private func foot(_ board: Board) -> some View {
        let offline = jira.machine.map(\.offline) ?? JiraMachineWords.unreachable
        let canImport = !model.draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.phase != .working && !model.isImporting && offline == nil
        let key = model.issue.key
        let followed = jira.project(forJiraKey: model.issue.projectKey, site: model.issue.site) != nil
        return VStack(alignment: .leading, spacing: 0) {
        if let failure = model.importFailure ?? offline.map(JiraMachineWords.off) {
            JiraSendFailure(words: failure, mayHaveGone: model.mayHaveGone, look: "Look on the board first: the ticket may already be there.") { Task { await model.importAgain(jira.machine) } }
                .padding(.horizontal, 18).padding(.bottom, 10)
        }
        TaskSheetFooter(cancel: onDone,
                               secondary: TaskSheetAction(title: JiraImportWords.triage, keys: "⌘⇧↩", enabled: canImport,
                                                          help: offline.map(JiraMachineWords.off) ?? "Make the ticket on the Harness and start it") { importIssue(triage: true) },
                               primary: TaskSheetAction(title: model.isImporting ? "Importing…" : JiraImportWords.confirm, keys: "⌘↩", enabled: canImport,
                                                        help: "Make the ticket in Intake, linked to \(key); nothing is sent to Jira") {
                                   importIssue(triage: false)
                               }) {
            Label(JiraImportWords.linked(key), systemImage: "link").font(.system(size: 11.5)).foregroundStyle(.secondary)
                .help(followed ? "Its status follows the ticket, as Harness → Projects maps it"
                               : "Linked on the board; \(model.issue.projectKey) isn't set up in Harness → Projects, so its status stays as it is")
        }
        }
    }

    /// What the machine made, and what of the sheet didn't go, with a way to send that again.
    private func machineFoot(_ made: JiraImported) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let problem = made.problem {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                    Text("The ticket is made; not all of the sheet went: \(problem)").fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    Spacer(minLength: 8)
                    Button(model.isImporting ? "Sending…" : "Send the rest") { Task { await model.finish(jira.machine) } }
                        .buttonStyle(InspectorButtonStyle(tone: .grey, height: 24)).disabled(model.isImporting)
                }
                .font(.system(size: 12)).foregroundStyle(JiraInk.amberText)
            }
            HStack(spacing: 8) {
                Image(systemName: made.created ? "checkmark" : "info.circle").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(made.created ? InspectorInk.added : Color.secondary)
                Text(JiraImportWords.done(made, key: model.issue.key)).font(.system(size: 12.5))
                Spacer()
                Button("Done", action: onDone).buttonStyle(InspectorButtonStyle(tone: .grey, height: 28))
                Button("Open ticket") { onOpenTicket(made.ticket) }.buttonStyle(InspectorButtonStyle(tone: .primary, height: 28))
                    .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .overlay(alignment: .top) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
        .transition(.opacity)
    }

    // MARK: Doing

    /// Import, or Import and triage: the user's click (or its keys) only.
    private func importIssue(triage: Bool) {
        guard model.onMachine == nil, model.phase != .working,
              !model.draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task { await model.importToMachine(jira.machine, triage: triage) }
    }

    private func summarize() {
        Task { await model.summarize() }
    }

    private func perform(_ action: JiraDigestBlock.Action) {
        switch action {
        case .systemSettings: if !HookServer.isTestHost { AssistantPane.openAppleIntelligenceSettings() }
        case .assistant: island.openSettings(at: .assistant)
        case .anotherEngine: pickingEngine = true
        }
    }

    private func open(_ url: String) {
        guard let u = URL(string: url), !HookServer.isTestHost else { return }
        NSWorkspace.shared.open(u)
    }
}
