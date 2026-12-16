import AppKit
import LunaDesign
import LunaMachine
import SwiftUI
import BuddyEngine

/// What the task's inspector and its full page both say, pure: the Luna UI
/// Study's TaskInspector and TaskDetail artboards word every field the same.
enum TaskWords {
    /// "Build · 2": the stage, and how many cards it holds.

    /// "3h · 1h 10m spent", "3h", "1h 10m spent", or nil.
    nonisolated static func estimateLine(estimate: Int?, actualSeconds: Int) -> String? {
        let spent = actualSeconds >= 60 ? "\(BoardLogic.duration(minutes: actualSeconds / 60)) spent" : nil
        switch (estimate.map { BoardLogic.duration(minutes: $0) }, spent) {
        case let (e?, s?): return "\(e) · \(s)"
        case let (e?, nil): return e
        case let (nil, s?): return s
        default: return nil
        }
    }

    /// "Today 10:00", "Tomorrow", "Wed 22 Oct 14:30"; with `range`, "Today 10:00 – 11:30".
    nonisolated static func plannedLine(day: String?, start: Int?, estimate: Int?, today: String, range: Bool = false) -> String? {
        guard let day else { return nil }
        let name: String
        switch BoardLogic.days(from: today, to: day) {
        case 0: name = "Today"
        case 1: name = "Tomorrow"
        case -1: name = "Yesterday"
        default:
            let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("EEE d MMM")
            name = BoardLogic.date(ofDay: day).map { f.string(from: $0) } ?? day
        }
        guard let start else { return name }
        func clock(_ m: Int) -> String { String(format: "%02d:%02d", (m / 60) % 24, m % 60) }
        if range, let e = estimate { return "\(name) \(clock(start)) – \(clock(start + e))" }
        return "\(name) \(clock(start))"
    }

    /// "3 of 4".
    nonisolated static func count(_ checks: [BoardCheck]) -> String? {
        checks.isEmpty ? nil : "\(checks.filter(\.done).count) of \(checks.count)"
    }

    /// "3 of 13": where a ticket sits in the board's order.
    nonisolated static func position(of id: UUID, in order: [UUID]) -> String? {
        guard let i = order.firstIndex(of: id) else { return nil }
        return "\(i + 1) of \(order.count)"
    }

    /// "Created Tue 09:12 · updated 10:24".
    nonisolated static func createdLine(created: Date, updated: Date, calendar: Calendar = .current) -> String {
        let day = DateFormatter(); day.setLocalizedDateFormatFromTemplate("EEE HH:mm")
        let time = DateFormatter(); time.setLocalizedDateFormatFromTemplate("HH:mm")
        let same = calendar.isDate(created, inSameDayAs: updated)
        return "Created \(day.string(from: created)) · updated \(same ? time.string(from: updated) : day.string(from: updated))"
    }

    /// The priority menu, the study's order: Urgent 1, High 2, Medium 3, Low 4, then none 0.
    nonisolated static let priorityOrder = BoardPriority.menuOrder

    /// "Medium · from triage P2" while triage's priority stands in for yours; else the level's name.
    nonisolated static func priorityLine(_ task: BoardTask) -> String {
        task.priorityFromTriage.map { "\(task.effectivePriority.label) · from triage \($0)" } ?? task.effectivePriority.label
    }

    nonisolated static func priorityKey(_ p: BoardPriority) -> Int {
        switch p {
        case .urgent: 1
        case .high: 2
        case .medium: 3
        case .low: 4
        case .none: 0
        }
    }

    /// The picker's rows: bars for Low to High as Effort draws them, the square for Urgent.
    nonisolated static func priorityRows() -> [PopoverListRow] {
        priorityOrder.map { p in
            let bars: Double? = switch p {
            case .low: 1.0 / 3
            case .medium: 2.0 / 3
            case .high: 1
            default: nil
            }
            return PopoverListRow(id: p.rawValue, title: p.label, symbol: bars == nil ? p.symbol.name : nil,
                                  bars: bars, key: priorityKey(p))
        }
    }

    /// The stages a ticket can be moved to, its own included (`BoardLogic.reachable`).
    nonisolated static func stageRows(current: BoardStage, reachable: [BoardStage] = BoardStage.allCases) -> [PopoverListRow] {
        BoardStage.allCases.filter { $0 == current || reachable.contains($0) }.map { s in
            PopoverListRow(id: s.rawValue, title: s.name, detail: s.purpose, symbol: s.symbol)
        }
    }

    nonisolated static let estimates = [5, 10, 15, 20, 30, 45, 60, 90, 120, 180, 240, 480]

    /// Due, picked like Planned: No due date, Today, Tomorrow and the next days.
    nonisolated static func dueRows(today: String) -> [PopoverListRow] {
        [PopoverListRow(id: "none", title: "No due date")] + (0..<7).map { n in
            let d = BoardLogic.day(today, plus: n)
            return PopoverListRow(id: d, title: plannedLine(day: d, start: nil, estimate: nil, today: today) ?? d)
        }
    }

    /// A due day is due at its end: 23:59.
    nonisolated static func dueDate(day: String, calendar: Calendar = .current) -> Date? {
        BoardLogic.date(ofDay: day).flatMap { calendar.date(bySettingHour: 23, minute: 59, second: 0, of: $0) }
    }

    /// Today at a minute of the day.
    nonisolated static func date(minute: Int) -> Date {
        Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date()
    }

    /// "33m", "1h 42m of 1h 30m".
    nonisolated static func actualLine(_ t: BoardTask) -> String {
        let actual = BoardLogic.duration(minutes: t.actualSeconds / 60)
        return t.estimateMinutes.map { "\(actual) of \(BoardLogic.duration(minutes: $0))" } ?? actual
    }

    /// The pane's inset, the same on every section.
    static let inset: CGFloat = 16

    /// The row a due date picks in that list: its day.
    nonisolated static func dueRow(_ due: Date?) -> String { due.map { BoardLogic.dayKey($0) } ?? "none" }
}

/// A chip holding a field, that opens its editor: 24 pt in the inspector, 26 on the page.
struct TaskFieldChip<Label: View, Editor: View>: View {
    var height: CGFloat = 24
    var help = ""
    /// Held outside when something else opens it too (Import's "Try another engine").
    var isOpen: Binding<Bool>? = nil
    @ViewBuilder let label: () -> Label
    @ViewBuilder let editor: (_ close: @escaping () -> Void) -> Editor
    @State private var open = false

    private var shown: Binding<Bool> { isOpen ?? $open }

    var body: some View {
        Button { shown.wrappedValue.toggle() } label: {
            HStack(spacing: 6) { label() }
                .font(.system(size: 12)).lineLimit(1)
                .padding(.horizontal, 9).frame(height: height)
                .background(WindowChrome.raised, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(shown.wrappedValue ? SettingsTheme.accent : Color.primary.opacity(0.1)))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(help)
        .popover(isPresented: shown, arrowEdge: .bottom) { editor { shown.wrappedValue = false } }
    }
}

/// A key above its value, in the inspector's two-column grid; a click opens its editor.
struct TaskDetailCell<Value: View, Editor: View>: View {
    let key: String
    @ViewBuilder let value: () -> Value
    @ViewBuilder let editor: (_ close: @escaping () -> Void) -> Editor
    @State private var open = false
    @State private var hovered = false

    var body: some View {
        Button { open.toggle() } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(key).font(.system(size: 10.5)).foregroundStyle(.secondary)
                HStack(spacing: 6) { value() }.font(.system(size: 12.5)).lineLimit(1)
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovered || open ? Color.primary.opacity(0.04) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .popover(isPresented: $open, arrowEdge: .bottom) { editor { open = false } }
        .accessibilityLabel(key)
    }
}

/// A key beside its value, the full page's rail: 92 pt keys, rows 30 high.
struct TaskRailRow<Value: View>: View {
    let key: String
    @ViewBuilder let value: () -> Value

    var body: some View {
        HStack(spacing: 10) {
            Text(key).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 92, alignment: .leading)
            HStack(spacing: 6) { value() }.font(.system(size: 12.5)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 30)
    }
}

/// A section's heading: 12 pt semibold, its count after it, a link at the end.
struct TaskHeading<Trailing: View>: View {
    let title: String
    var count: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary.opacity(0.85))
            if let count { Text(count).font(.system(size: 12, weight: .medium)).foregroundStyle(.tertiary) }
            Spacer(minLength: 0)
            trailing()
        }
        .accessibilityAddTraits(.isHeader)
    }
}

extension TaskHeading where Trailing == EmptyView {
    init(title: String, count: String? = nil) {
        self.init(title: title, count: count) { EmptyView() }
    }
}

/// The study's checkbox: 15 pt, a ring when open, green with a white tick when done.
struct GreenCheckboxStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(configuration.isOn ? Color(hex: BotState.finished.hex) : .clear)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(configuration.isOn ? .clear : Color.primary.opacity(0.25), lineWidth: 1.5)
                    if configuration.isOn {
                        Image(systemName: "checkmark").font(.system(size: 8.5, weight: .heavy)).foregroundStyle(.white)
                    }
                }
                .frame(width: 15, height: 15)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                configuration.label
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .animation(Motion.press(reduceMotion), value: configuration.isOn)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

/// One comment: who, when, what (Markdown). A status line is one quiet row.
struct CommentRow: View {
    let comment: BoardComment

    var body: some View {
        if comment.kind == .status {
            HStack(spacing: 6) {
                Circle().fill(Color.secondary.opacity(0.5)).frame(width: 5, height: 5)
                Text(comment.body).lineLimit(2)
                Spacer(minLength: 4)
                Text(BoardLogic.ago(comment.at, now: Date())).foregroundStyle(.tertiary)
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
        } else {
            HStack(alignment: .top, spacing: 8) {
                TaskAvatar(actor: Self.actor(comment), size: 18)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(comment.author == .you ? "You" : comment.name ?? "Agent").font(.system(size: 11, weight: .semibold))
                        Text("· \(Self.kindWord(comment.kind)) · \(BoardLogic.ago(comment.at, now: Date()))").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    MarkdownView(text: comment.body, baseSize: 12, tint: .primary, lineSpacing: 2, codeFill: Color.primary.opacity(0.07))
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(SettingsTheme.cardStroke))
                        .textSelection(.enabled)
                }
            }
        }
    }

    /// Who said it, as the ticket's history names an actor: the same marks as Activity and the Timeline.
    nonisolated static func actor(_ comment: BoardComment) -> TaskTimeline.Actor {
        switch comment.author {
        case .you: .init(kind: .person, name: "you")
        case .agent: .init(kind: .agent, name: comment.name ?? "")
        case .luna: .init(kind: .system, name: comment.name ?? "Luna")
        }
    }

    nonisolated static func kindWord(_ k: BoardComment.Kind) -> String {
        switch k {
        case .summary: "where it stands"
        case .note: "comment"
        case .question: "asked"
        case .answer: "replied"
        case .status: "update"
        }
    }
}

/// A ticket's pickers, the same in the inspector and the page.
struct TaskPickers {
    let taskId: UUID
    let store: BoardStore

    @MainActor func stage(current: BoardStage, close: @escaping () -> Void) -> some View {
        let reachable = store.task(taskId).map { BoardLogic.reachable($0, in: store.board) } ?? []
        return PopoverList(title: "Stage", rows: TaskWords.stageRows(current: current, reachable: reachable), chosen: current.rawValue, width: 320) { id in
            if let stage = BoardStage(rawValue: id) { store.place(taskId, to: stage) }
            close()
        }
    }

    @MainActor func priority(current: BoardPriority, close: @escaping () -> Void) -> some View {
        PopoverList(title: "Priority", rows: TaskWords.priorityRows(), chosen: current.rawValue, width: 230) { id in
            if let p = BoardPriority(rawValue: id) { store.edit(taskId) { $0.priority = p } }
            close()
        }
    }

    @MainActor func kind(current: BoardTaskKind, close: @escaping () -> Void) -> some View {
        PopoverList(title: "Type", rows: BoardTaskKind.allCases.map { PopoverListRow(id: $0.rawValue, title: $0.label, detail: $0.guidance, symbol: $0.symbol) },
                    chosen: current.rawValue, width: 300) { id in
            if let k = BoardTaskKind(rawValue: id) { store.edit(taskId) { $0.kind = k } }
            close()
        }
    }

    @MainActor func project(current: UUID?, close: @escaping () -> Void) -> some View {
        let rows = [PopoverListRow(id: "none", title: "No project")]
            + store.board.projects.filter { !$0.archived && !$0.paused }.map { PopoverListRow(id: $0.id.uuidString, title: $0.name, detail: $0.prefix) }
        return PopoverList(title: "Project", rows: rows, chosen: current?.uuidString ?? "none", width: 260) { id in
            setProject(UUID(uuidString: id))
            close()
        }
    }

    @MainActor func estimate(current: Int?, actualSeconds: Int, close: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PopoverList(title: "Estimate", rows: [PopoverListRow(id: "none", title: "None")]
                        + TaskWords.estimates.map { PopoverListRow(id: "\($0)", title: BoardLogic.duration(minutes: $0)) },
                        chosen: current.map { "\($0)" } ?? "none", width: 230) { id in
                store.edit(taskId) { $0.estimateMinutes = Int(id) }
                close()
            }
            Divider()
            HStack {
                Text("Spent").foregroundStyle(.secondary)
                Text(actualSeconds >= 60 ? BoardLogic.duration(minutes: actualSeconds / 60) : "None yet").monospacedDigit()
                Spacer()
                Button { store.edit(taskId) { $0.actualSeconds = max(0, $0.actualSeconds - 300) } } label: { Image(systemName: "minus") }
                    .help("Take off five minutes")
                Button { store.addActual(seconds: 300, to: taskId) } label: { Image(systemName: "plus") }
                    .help("Add five minutes")
            }
            .buttonStyle(.borderless).font(.system(size: 12))
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .frame(width: 230)
    }

    @MainActor func planned(_ task: BoardTask, close: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Planned").font(.system(size: 12, weight: .semibold))
            HStack(spacing: 6) {
                Button("Today") { store.schedule(taskId, on: store.today) }
                Button("Tomorrow") { store.schedule(taskId, on: BoardLogic.day(store.today, plus: 1)) }
                if task.day != nil { Button("Clear") { store.schedule(taskId, on: nil); close() } }
            }
            .buttonStyle(InspectorButtonStyle(tone: .grey, height: 24))
            if let day = task.day, let d = BoardLogic.date(ofDay: day) {
                DatePicker("Day", selection: Binding(get: { d }, set: { v in store.schedule(taskId, on: BoardLogic.dayKey(v)) }), displayedComponents: [.date])
                if let start = task.startMinute {
                    HStack {
                        DatePicker("At", selection: Binding(get: { TaskWords.date(minute: start) }, set: { v in
                            let c = Calendar.current.dateComponents([.hour, .minute], from: v)
                            store.edit(taskId) { $0.startMinute = (c.hour ?? 0) * 60 + (c.minute ?? 0) }
                        }), displayedComponents: [.hourAndMinute])
                        Button("No time") { store.edit(taskId) { $0.startMinute = nil } }.buttonStyle(.link)
                    }
                } else {
                    Button("Set a time") { store.edit(taskId) { $0.startMinute = 9 * 60 } }.buttonStyle(.link)
                }
            }
        }
        .font(.system(size: 12)).controlSize(.small)
        .padding(14).frame(width: 260)
    }

    @MainActor func due(_ task: BoardTask, close: @escaping () -> Void) -> some View {
        PopoverList(title: "Due", rows: TaskWords.dueRows(today: store.today), chosen: TaskWords.dueRow(task.dueAt), width: 220) { id in
            store.edit(taskId) { $0.dueAt = id == "none" ? nil : TaskWords.dueDate(day: id) }
            close()
        }
    }

    @MainActor func labels(_ task: BoardTask, text: Binding<String>, close: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Labels").font(.system(size: 12, weight: .semibold))
            TextField("Comma separated", text: text).textFieldStyle(.roundedBorder)
                .onSubmit {
                    let names = NewTaskSheet.labels(from: text.wrappedValue)
                    store.ensureLabels(names)
                    store.edit(taskId) { $0.labels = names }
                    close()
                }
            Text("↩ to keep").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .font(.system(size: 12)).padding(14).frame(width: 260)
        .onAppear { text.wrappedValue = task.labels.joined(separator: ", ") }
    }

    @MainActor func setProject(_ project: UUID?) {
        guard let project else { store.edit(taskId) { $0.projectId = nil }; return }
        store.moveToProject(taskId, project)
    }
}
