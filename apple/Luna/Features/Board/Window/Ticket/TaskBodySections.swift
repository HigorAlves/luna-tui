import LunaMachine
import LunaDesign
import SwiftUI
import BuddyEngine

/// The description, the acceptance criteria and the subtasks, as the Luna UI Study draws them on the page and in the inspector.
struct TaskBodySections: View {
    let ticket: MachineTicket
    let detail: TicketDetail?
    let task: BoardTask
    let store: BoardStore
    let readOnly: Bool
    /// The inspector: criteria first, the description cut to three lines.
    var compact = false
    var editRequest = 0
    var pendingEdit: Binding<Bool>? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 18 : 16) {
            if compact {
                TaskCriteria(ticket: ticket, detail: detail, task: task, store: store, readOnly: readOnly, short: true)
                TaskSubtasks(task: task, ticket: ticket, store: store, readOnly: readOnly, short: true)
                description
            } else {
                description
                TaskCriteria(ticket: ticket, detail: detail, task: task, store: store, readOnly: readOnly, short: false)
                TaskSubtasks(task: task, ticket: ticket, store: store, readOnly: readOnly)
            }
        }
    }

    @ViewBuilder private var description: some View {
        if readOnly {
            TicketBlock(title: "Description") { if task.brief.isEmpty { TicketNote("None") } else { TicketText(task.brief) } }
        } else {
            DescriptionEditor(text: task.brief, lines: compact ? 3 : nil, editRequest: editRequest, pendingEdit: pendingEdit) { v in store.edit(task.id) { $0.brief = v } }.id(task.id)
        }
    }
}

/// "Acceptance criteria 3 of 4": each with whether the stages passed it, and where.
struct TaskCriteria: View {
    let ticket: MachineTicket
    let detail: TicketDetail?
    let task: BoardTask
    let store: BoardStore
    let readOnly: Bool
    let short: Bool
    @State private var adding = ""

    struct Row: Identifiable, Equatable {
        let text: String
        let verdict: TaskTests.Verdict
        let passedIn: String?
        var id: String { text }
    }

    /// What the machine says of each criterion, else the ticket's own list, none of them judged yet.
    nonisolated static func rows(_ ticket: MachineTicket, _ detail: TicketDetail?) -> [Row] {
        if let status = detail?.criteriaStatus, !status.isEmpty { return status.map { Row(text: $0.text, verdict: $0.verdict, passedIn: $0.passedIn) } }
        return ticket.criteria.map { Row(text: $0, verdict: .pending, passedIn: nil) }
    }

    /// "3 of 4": the ticket's list says it before its detail is read.
    nonisolated static func count(_ ticket: MachineTicket, _ detail: TicketDetail?) -> String? {
        if let status = detail?.criteriaStatus, !status.isEmpty { return "\(status.count { $0.verdict == .pass }) of \(status.count)" }
        let total = max(ticket.criteria.count, ticket.criteriaTotal)
        return total > 0 ? "\(ticket.criteriaDone) of \(total)" : nil
    }

    var body: some View {
        let rows = Self.rows(ticket, detail)
        VStack(alignment: .leading, spacing: 8) {
            TaskHeading(title: "Acceptance criteria", count: Self.count(ticket, detail))
            // The page's rows are 24 apart as the study draws them; beside the board, 22.
            VStack(alignment: .leading, spacing: short ? 6 : 8.5) {
                ForEach(rows) { row in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        TaskCheck(state: row.verdict == .pass ? .done : row.verdict == .fail ? .failed : .open)
                        Text(row.text).font(.system(size: short ? 12.5 : 13)).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if !short, let stage = row.passedIn { Text("passed in \(stage)").font(.system(size: 11)).foregroundStyle(InspectorInk.added) }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(row.text), \(row.verdict == .pass ? "passed" : row.verdict == .fail ? "failed" : "not judged")")
                }
                if !readOnly && !short { TaskAddField(hint: "Add a criterion", text: $adding) { text in store.edit(task.id) { $0.acceptance.append(BoardCheck(text: text)) } } }
            }
        }
    }
}

/// "Subtasks 1 of 3" with its bar; each a box you tick.
struct TaskSubtasks: View {
    let task: BoardTask
    let ticket: MachineTicket
    let store: BoardStore
    let readOnly: Bool
    var short = false
    @State private var adding = ""

    var body: some View {
        let done = task.checklist.count { $0.done }, total = task.checklist.count
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TaskHeading(title: "Subtasks", count: total > 0 ? "\(done) of \(total)" : nil).fixedSize()
                if total > 0 {
                    Capsule().fill(Color.primary.opacity(0.08)).frame(width: 80, height: 4)
                        .overlay(alignment: .leading) { Capsule().fill(SettingsTheme.accent).frame(width: 80 * Double(done) / Double(total), height: 4) }
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: short ? 6 : 8.5) {
                ForEach(task.checklist) { c in
                    Toggle(isOn: Binding(get: { c.done }, set: { v in store.edit(task.id) { t in if let i = t.checklist.firstIndex(where: { $0.id == c.id }) { t.checklist[i].done = v } } })) {
                        Text(c.text).strikethrough(c.done).foregroundStyle(c.done ? Color.secondary : Color.primary)
                    }
                    .toggleStyle(GreenCheckboxStyle()).font(.system(size: 13)).disabled(readOnly)
                }
                if !readOnly { TaskAddField(hint: "Add a subtask", text: $adding) { text in store.edit(task.id) { $0.checklist.append(BoardCheck(text: text)) } } }
            }
        }
    }
}

/// A 15 pt box that only says: green and ticked, red and crossed, or open.
struct TaskCheck: View {
    enum State { case done, failed, open }
    let state: State

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(state == .done ? Color(hex: BotState.finished.hex) : state == .failed ? Color(hex: BotState.error.hex) : .clear)
            RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(state == .open ? Color.primary.opacity(0.25) : .clear, lineWidth: 1.5)
            if state != .open { Image(systemName: state == .done ? "checkmark" : "xmark").font(.system(size: 8.5, weight: .heavy)).foregroundStyle(.white) }
        }
        .frame(width: 15, height: 15)
        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
        .accessibilityHidden(true)
    }
}

/// "+ Add a subtask": a line you type into and press ↩.
struct TaskAddField: View {
    let hint: String
    @Binding var text: String
    let add: (String) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "plus").font(.system(size: 10)).foregroundStyle(.tertiary).frame(width: 15)
            TextField("", text: $text, prompt: Text(hint).foregroundStyle(.tertiary)).accessibilityLabel(hint).textFieldStyle(.plain).font(.system(size: 12)).onSubmit {
                let typed = text.trimmingCharacters(in: .whitespaces)
                guard !typed.isEmpty else { return }
                add(typed)
                text = ""
            }
        }
    }
}
