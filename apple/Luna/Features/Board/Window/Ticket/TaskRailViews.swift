import LunaMachine
import LunaDesign
import SwiftUI
import BuddyEngine

/// The ticket's own fields, each a chip that opens its list: the design's order, stage, priority, project, type, estimate, due, labels.
struct TaskChipsRow: View {
    let task: BoardTask
    let ticket: MachineTicket
    let store: BoardStore
    let offline: String?
    /// The inspector shows four: stage, priority, due, estimate.
    var compact = false
    var now = Date()

    var body: some View {
        let stage = BoardLogic.stage(of: task), pickers = TaskPickers(taskId: task.id, store: store), board = store.board
        let project = ticket.projectRef.map { ($0.name, $0.hue) } ?? board.project(task.projectId).map { ($0.name, $0.hue) }
        WrapLayout(spacing: 6) {
            TaskFieldChip(height: compact ? 24 : 26, help: "Stage: where the Harness says it is") {
                Image(systemName: stage.symbol).font(.system(size: 11)).foregroundStyle(.secondary); Text(stage.name)
            } editor: { close in pickers.stage(current: stage, close: close) }
            TaskFieldChip(height: compact ? 24 : 26, help: "Priority") {
                PriorityGlyph(priority: task.effectivePriority); Text(TaskWords.priorityLine(task)).foregroundStyle(task.effectivePriority == .urgent ? InspectorInk.removed : Color.primary)
            } editor: { close in pickers.priority(current: task.priority, close: close) }
            if !compact {
                TaskFieldChip(height: 26, help: "Project") {
                    if let project { Circle().fill(Color(hex: BoardPalette.hex(project.1))).frame(width: 6, height: 6); Text(project.0) }
                    else { Text("Project").foregroundStyle(.tertiary) }
                } editor: { close in pickers.project(current: task.projectId, close: close) }
                if let kind = Self.kind(task, ticket) {
                    TaskFieldChip(height: 26, help: "Kind") { Text(kind) } editor: { close in pickers.kind(current: task.kind, close: close) }
                }
                if let type = Self.type(ticket) {
                    Text(type).font(.system(size: 12)).lineLimit(1).padding(.horizontal, 9).frame(height: 26)
                        .background(WindowChrome.raised, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
                        .help("Type of work, from triage")
                }
            }
            if compact {
                due(pickers)
                estimate(pickers)
            } else {
                estimate(pickers)
                due(pickers)
                if !task.labels.isEmpty || !ticket.labelRefs.isEmpty { labels(pickers) }
            }
            if let clock = BoardClocks.cardClock(task, now: now) { TaskClockChip(clock: clock, height: compact ? 24 : 26) }
            if let session = task.machine?.session {
                InspectorPill(text: "\(session.agent) holds it", fill: InspectorInk.working.opacity(0.14), ink: InspectorInk.working, size: 11, weight: .semibold, vertical: 4, horizontal: 9, radius: 7).frame(height: compact ? 24 : 26)
            }
        }
        .disabled(offline != nil)
    }

    /// "Bug": the kind you gave it, else the one triage wrote; a plain task says nothing.
    nonisolated static func kind(_ task: BoardTask, _ ticket: MachineTicket) -> String? {
        if task.kind != .task { return task.kind.label }
        return ticket.card.record?.kind.replacingOccurrences(of: "_", with: " ").sentence
    }

    /// "Backend": the type of work triage wrote, alone.
    nonisolated static func type(_ ticket: MachineTicket) -> String? {
        ticket.card.record?.typeOfWork?.replacingOccurrences(of: "_", with: " ").sentence
    }

    @ViewBuilder private func estimate(_ pickers: TaskPickers) -> some View {
        TaskFieldChip(height: compact ? 24 : 26, help: "Estimate") {
            if let e = task.estimateMinutes { Image(systemName: "timer").font(.system(size: 10)).foregroundStyle(.secondary); Text(BoardLogic.duration(minutes: e)) }
            else { Text("Estimate").foregroundStyle(.tertiary) }
        } editor: { close in pickers.estimate(current: task.estimateMinutes, actualSeconds: task.actualSeconds, close: close) }
    }

    @ViewBuilder private func due(_ pickers: TaskPickers) -> some View {
        let chip = task.dueAt.flatMap { BoardLogic.dueChip($0, now: now) }
        TaskFieldChip(height: compact ? 24 : 26, help: "Due") {
            if let due = task.dueAt { Text(chip?.text ?? due.formatted(.dateTime.day().month(.abbreviated))).foregroundStyle(chip?.late == true ? InspectorInk.removed : Color.primary) }
            else { Text("Due").foregroundStyle(.tertiary) }
        } editor: { close in pickers.due(task, close: close) }
    }

    @ViewBuilder private func labels(_ pickers: TaskPickers) -> some View {
        TaskFieldChip(height: 26, help: "Labels") {
            ForEach(ticket.labelRefs.isEmpty ? task.labels.map { TaskLabelRefless($0) } : ticket.labelRefs.map { TaskLabelRefless($0.name) }, id: \.name) { TaskTag(text: $0.name) }
        } editor: { close in TaskLabelsEditor(task: task, store: store, close: close) }
    }
}

/// The machine's clock that counts now, as the card's clock chip: grey, amber from 80 %, red past it ("over by 1h 10m").
struct TaskClockChip: View {
    let clock: BoardClocks.Clock
    var height: CGFloat = 26

    var body: some View {
        let ink: Color = clock.tone == .over ? InspectorInk.removed : clock.tone == .warn ? InspectorInk.approval : .secondary
        HStack(spacing: 5) {
            Image(systemName: "timer").font(.system(size: 10, weight: .semibold))
            Text(BoardClocks.text(clock, prefix: true)).monospacedDigit()
        }
        .font(.system(size: 12)).foregroundStyle(ink).lineLimit(1)
        .padding(.horizontal, 9).frame(height: height)
        .background(clock.tone == .plain ? WindowChrome.raised : ink.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(clock.tone == .plain ? Color.primary.opacity(0.1) : .clear))
        .accessibilityElement(children: .combine)
        .help("The Harness's clock: \(BoardClocks.text(clock, prefix: true))")
    }
}

private struct TaskLabelRefless { let name: String; init(_ name: String) { self.name = name } }

/// A label as a small grey tag.
struct TaskTag: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 10.5)).foregroundStyle(Color.primary.opacity(0.75))
            .padding(.horizontal, 7).frame(height: 18).background(Color.primary.opacity(0.06), in: Capsule())
    }
}

/// The live run, as a card ringed in the working colour: who works, the phase, what it has cost, and Open session / Stop.
struct TaskRunCard: View {
    let card: TaskRunWords.Card
    let desk: KeyDesk
    var live: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            RunRing(status: .working).frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(Text(card.lead).fontWeight(.semibold))\(card.rest.map { " · \($0)" } ?? "")").font(.system(size: 12.5)).lineLimit(2)
                Text(card.line).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let live { Button("Open session") { live() }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 26)) }
            ForEach(stop) { row in
                Button { desk.fire(row) } label: { HStack(spacing: 6) { Text("Stop"); InspectorKeycap(keys: row.keycap) }.fixedSize() }
                    .buttonStyle(InspectorButtonStyle(tone: .grey, height: 26)).disabled(!row.isOn).help(row.reason.map { "Off: \($0)" } ?? row.label)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WindowChrome.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(hex: BotState.working.hex), lineWidth: 1.5))
    }

    private var stop: [KeyRow] { desk.shown.rows.filter { $0.id.part == TicketPage.gatePart && TicketGateKeys.action(of: $0.id, part: $0.id.part) == .abort } }
}

/// The inspector's smaller run strip: "Working · phase 3 of 5 · $1.42 of $5", Open session.
struct TaskRunStripLine: View {
    let card: TaskRunWords.Card
    var live: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            RunRing(status: .working).frame(width: 14, height: 14)
            Text("\(Text("Working").fontWeight(.semibold)) · \(Self.rest(card))").font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 6)
            if let live { Button("Open session") { live() }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 24)) }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WindowChrome.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(hex: BotState.working.hex), lineWidth: 1.5))
    }

    /// "phase 3 of 5 · $1.42 of $5": the card's phase, and the last part of its line, the spend.
    nonisolated static func rest(_ card: TaskRunWords.Card) -> String {
        [card.rest?.components(separatedBy: ",").first, card.line.components(separatedBy: " · ").last.flatMap { $0.contains("$") ? $0 : nil }].compactMap { $0 }.joined(separator: " · ")
    }
}

/// What the running stage does now, whole, and how long ago the machine said it: "Rebasing onto main · 3 min ago".
struct TaskActivityLine: View {
    let activity: TaskActivity
    var now = Date()

    var body: some View {
        let ago = TicketWhen.ago(activity.at, now: now)
        HStack(alignment: .top, spacing: 8) {
            ProgressView().controlSize(.mini)
            Text("\(activity.label)\(Text(ago.isEmpty ? "" : " · \(ago)").foregroundStyle(.secondary))")
                .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The page's rail: Properties, Agent, Links, Clocks, and the foot.
struct TaskPropertiesRail: View {
    @Environment(BoardNavigator.self) private var nav
    let task: BoardTask
    let ticket: MachineTicket
    let workspace: TicketWorkspace
    let store: BoardStore
    let offline: String?
    let onOpen: (TicketReference) -> Void
    var now = Date()

    private var detail: TicketDetail? { workspace.detail }

    var body: some View {
        let board = store.board, pickers = TaskPickers(taskId: task.id, store: store)
        VStack(alignment: .leading, spacing: 14) {
            if workspace.section == .timeline, let timeline = workspace.timeline ?? workspace.stages {
                TaskTimeRail(timeline: timeline, clocks: clocks(timeline: timeline))
            } else {
                block("Properties") {
                    TaskRailRow(key: "Stage") { chip { Image(systemName: BoardLogic.stage(of: task).symbol).font(.system(size: 11)); Text(Self.stage(task, ticket)) } editor: { close in pickers.stage(current: BoardLogic.stage(of: task), close: close) } }
                    TaskRailRow(key: "Priority") { chip { PriorityGlyph(priority: task.effectivePriority); Text(TaskWords.priorityLine(task)) } editor: { close in pickers.priority(current: task.priority, close: close) } }
                    TaskRailRow(key: "Project") {
                        chip {
                            if let p = ticket.projectRef.map({ ($0.name, $0.hue) }) ?? board.project(task.projectId).map({ ($0.name, $0.hue) }) { Circle().fill(Color(hex: BoardPalette.hex(p.1))).frame(width: 6, height: 6); Text(p.0) } else { Text("None") }
                        } editor: { close in pickers.project(current: task.projectId, close: close) }
                    }
                    TaskRailRow(key: "Kind") { chip { Text(TaskChipsRow.kind(task, ticket) ?? "Task") } editor: { close in pickers.kind(current: task.kind, close: close) } }
                    if let type = TaskChipsRow.type(ticket) { TaskRailRow(key: "Type") { Text(type) } }
                    TaskRailRow(key: "Labels") {
                        chip {
                            if ticket.labelRefs.isEmpty && task.labels.isEmpty { Text("None").foregroundStyle(.tertiary) }
                            ForEach(ticket.labelRefs.isEmpty ? task.labels : ticket.labelRefs.map(\.name), id: \.self) { TaskTag(text: $0) }
                        } editor: { close in TaskLabelsEditor(task: task, store: store, close: close) }
                    }
                    TaskRailRow(key: "Estimate") { chip { Text(TaskWords.estimateLine(estimate: task.estimateMinutes, actualSeconds: task.actualSeconds) ?? "None").foregroundStyle(task.estimateMinutes == nil ? .tertiary : .primary) } editor: { close in pickers.estimate(current: task.estimateMinutes, actualSeconds: task.actualSeconds, close: close) } }
                    TaskRailRow(key: "Due") {
                        chip {
                            let late = task.dueAt.map { $0 < now } ?? false
                            Text(task.dueAt.map { Self.due($0, now: now) } ?? "None").foregroundStyle(task.dueAt == nil ? Color.secondary : late || (task.dueAt.flatMap { BoardLogic.dueChip($0, now: now) }?.late ?? false) ? InspectorInk.removed : Color.primary)
                        } editor: { close in pickers.due(task, close: close) }
                    }
                    TaskRailRow(key: "Planned") { chip { Text(TaskWords.plannedLine(day: task.day, start: task.startMinute, estimate: task.estimateMinutes, today: store.today, range: true) ?? "Not planned").foregroundStyle(task.day == nil ? .tertiary : .primary) } editor: { close in pickers.planned(task, close: close) } }
                }
                divider
                block("Agent") {
                    TaskRailRow(key: "Harness") { Text(Self.harness(task, board)) }
                    TaskRailRow(key: "Runs on") {
                        let stage = BoardLogic.stage(of: task).name
                        if let mark = Self.engine(ticket, detail, stage: stage) { HarnessMark(engine: mark, size: 12) }
                        Text(Self.runsOn(ticket, detail, stage: stage) ?? "Not yet").foregroundStyle(Self.runsOn(ticket, detail, stage: stage) == nil ? .tertiary : .primary)
                    }
                    TaskRailRow(key: "Spent") { Text(TaskRunWords.spend(detail?.spentUsd ?? ticket.spentUsd, ticket.ceilingUsd) ?? "Nothing yet").foregroundStyle(ticket.spentUsd == nil && detail?.spentUsd == nil ? .tertiary : .primary) }
                }
                divider
                block("Links") {
                    TaskRailRow(key: "Branch") { Text(task.branch ?? "None yet").font(.system(size: 11.5, design: .monospaced)).truncationMode(.middle).foregroundStyle(task.branch == nil ? .tertiary : .primary) }
                    TaskRailRow(key: "Pull request") { Text(Self.pullRequest(ticket, detail, stage: BoardLogic.stage(of: task))).foregroundStyle(detail?.pr == nil && ticket.session?.pr == nil ? .secondary : .primary) }
                    if let j = ticket.card.jira {
                        TaskRailRow(key: "Jira") {
                            Button { nav.showJira(issue: j.key) } label: { Text(j.key).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(SettingsTheme.accent) }
                                .buttonStyle(.plain).help("Open \(j.key) in Jira")
                            if let status = j.status { InspectorPill(text: status.uppercased(), fill: Color(hex: "#3B82F6").opacity(0.15), ink: InspectorInk.working, size: 10, weight: .bold, vertical: 2, horizontal: 6, radius: 4) }
                        }
                    }
                }
                let parts = workspace.parts
                if !parts.isEmpty { TicketPartsList(parts: parts, onOpen: onOpen) }
                if !workspace.references.isEmpty { TicketReferences(workspace: workspace, onOpen: onOpen) }
                let clocks = TaskClocks.lines(ticket, stage: BoardLogic.stage(of: task).name, now: now)
                if !clocks.isEmpty {
                    divider
                    block("Clocks") { ForEach(clocks, id: \.label) { line in TaskRailRow(key: line.label) { Text(line.value).foregroundStyle(line.tone == .over ? InspectorInk.removed : line.tone == .warn ? InspectorInk.approval : Color.primary) } } }
                }
            }
            Spacer(minLength: 12)
            Text(workspace.section == .timeline ? "Times are wall-clock: nights and weekends count, as the clocks do." : TaskWords.createdLine(created: task.createdAt, updated: task.updatedAt))
                .font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var divider: some View { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }

    private func block<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.bottom, 4)
            content()
        }
    }

    private func chip<V: View, E: View>(@ViewBuilder _ label: @escaping () -> V, @ViewBuilder editor: @escaping (_ close: @escaping () -> Void) -> E) -> some View {
        RailValue(label: label, editor: editor).disabled(offline != nil)
    }

    /// The clocks beside the time that went: the machine's, and the moves back.
    private func clocks(timeline: TaskTimeline) -> [(String, String)] {
        var out = TaskClocks.lines(ticket, stage: BoardLogic.stage(of: task).name, now: now).map { ($0.label, $0.value) }
        out.append(("Moves back", timeline.movesBack == 0 ? "None" : timeline.movesBack == 1 ? "Once" : "\(timeline.movesBack) times"))
        return out
    }

    nonisolated static func stage(_ task: BoardTask, _ ticket: MachineTicket) -> String {
        let stage = BoardLogic.stage(of: task)
        return stage == .build ? ticket.buildPhase.map { "\(stage.name) · \($0.n) / \($0.of)" } ?? stage.name : stage.name
    }

    /// "Today, 23:59", or the day.
    nonisolated static func due(_ date: Date, now: Date) -> String {
        let cal = Calendar.current
        // A 24-hour clock whatever the locale: the format style would say "11:59" on a 12-hour Mac.
        let hm = cal.dateComponents([.hour, .minute], from: date)
        let time = String(format: "%02d:%02d", hm.hour ?? 0, hm.minute ?? 0)
        if cal.isDate(date, inSameDayAs: now) { return "Today, \(time)" }
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: now), cal.isDate(date, inSameDayAs: tomorrow) { return "Tomorrow, \(time)" }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) + ", \(time)"
    }

    /// "The project's recipe", or the recipe's name.
    nonisolated static func harness(_ task: BoardTask, _ board: Board) -> String {
        let id = board.project(task.projectId)?.harnessId
        return id.flatMap { id in HarnessRecipe.builtIns.first { $0.id == id }?.name } ?? "The project's recipe"
    }

    /// "Opus 5.5 · High": the engine of the stage it is on, or of the last that ran.
    nonisolated static func runsOn(_ ticket: MachineTicket, _ detail: TicketDetail?, stage: String? = nil) -> String? {
        let ran = detail?.engines.filter { $0.ranOn != nil } ?? []
        guard let run = ran.first(where: { $0.stage == stage }) ?? ran.last else { return ticket.card.engines.values.first.flatMap(TaskRunWords.engineName) }
        return [TaskRunWords.model(run.modelId) ?? run.ranOn, run.effort?.capitalized].compactMap { $0 }.joined(separator: " · ")
    }

    /// The mark of the engine "Runs on" names.
    nonisolated static func engine(_ ticket: MachineTicket, _ detail: TicketDetail?, stage: String?) -> HarnessEngine? {
        let ran = detail?.engines.filter { $0.ranOn != nil } ?? []
        let id = (ran.first { $0.stage == stage } ?? ran.last)?.ranOn ?? ticket.card.engines.values.first
        return id.flatMap { HarnessEngine(rawValue: String($0.split(separator: ":").first ?? "")) }
    }

    nonisolated static func pullRequest(_ ticket: MachineTicket, _ detail: TicketDetail?, stage: BoardStage) -> String {
        if let pr = detail?.pr { return "#\(pr.number)" + (pr.state.map { " · \($0.rawValue)" } ?? "") }
        if let pr = ticket.session?.pr { return "#\(pr.number)" + (pr.state.map { " · \($0)" } ?? "") }
        return stage.rawValue == "build" || stage.rawValue == "verify" ? "Opens at the end of Build" : "None yet"
    }
}

/// A rail value that opens its list on a click, the design's hover tile.
private struct RailValue<Label: View, Editor: View>: View {
    @ViewBuilder let label: () -> Label
    @ViewBuilder let editor: (_ close: @escaping () -> Void) -> Editor
    @State private var open = false
    @State private var hovered = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 6) { label() }.font(.system(size: 12.5)).lineLimit(1)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(hovered || open ? Color.primary.opacity(0.04) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain).padding(.leading, -7)
        .onHover { hovered = $0 }
        .popover(isPresented: $open, arrowEdge: .bottom) { editor { open = false } }
    }
}

/// The labels' list: typed, comma separated, kept with ↩.
struct TaskLabelsEditor: View {
    let task: BoardTask
    let store: BoardStore
    let close: () -> Void
    @State private var text = ""

    var body: some View { TaskPickers(taskId: task.id, store: store).labels(task, text: $text, close: close) }
}

/// The inspector's strip for a ticket that waits on you or can't be reached: what it asks, and the way to the page that answers it.
struct TaskWaitingStrip: View {
    let text: String
    var offline = false
    var onOpen: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: offline ? "exclamationmark.triangle" : "hourglass").font(.system(size: 11)).foregroundStyle(InspectorInk.approval).frame(width: 14)
            Text("\(Text(offline ? "Can't be reached" : "Waiting on you").fontWeight(.semibold)) · \(text)").font(.system(size: 12)).lineLimit(2)
            Spacer(minLength: 6)
            if let onOpen, !offline { Button("Open") { onOpen() }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 24)) }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WindowChrome.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(hex: BotState.approval.hex), lineWidth: 1.5))
        .accessibilityElement(children: .combine)
    }
}

/// The digit that jumps to a tab, small and before its name, so it is never read as the count after it.
struct TabDigit: View {
    let digit: Int
    var body: some View {
        Text("\(digit)").font(.system(size: 9.5, weight: .medium, design: .monospaced)).foregroundStyle(.tertiary)
            .frame(width: 14, height: 14)
            .overlay(RoundedRectangle(cornerRadius: 3.5).strokeBorder(Color.primary.opacity(0.14)))
            .accessibilityHidden(true)
    }
}
