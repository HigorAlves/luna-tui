import SwiftUI
import LunaDesign
import AppKit

/// The New task study's sheet, in pieces: New task and Jira's Import are
/// both drawn from these, so the two read as one sheet. The breadcrumb with
/// its close, the 20 pt title, the 26 pt chips over the board's own lists, the
/// boxed Description, and the foot (esc · Cancel · a second action · the
/// primary, each with its keycap).

/// The breadcrumb: what the sheet is about › the page, then what sits at the
/// right, then close (esc).
struct TaskSheetHeader<Crumb: View, Trailing: View>: View {
    let page: String
    let close: () -> Void
    @ViewBuilder var crumb: () -> Crumb
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 6) {
            crumb()
            Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
            Text(page).fontWeight(.semibold).foregroundStyle(.primary)
            Spacer()
            trailing()
            InspectorIconButton(symbol: "xmark", help: "Close (esc)") { close() }
                .keyboardShortcut(.escape, modifiers: [])
        }
        .font(.system(size: 12)).foregroundStyle(.secondary)
        .padding(.horizontal, 18).padding(.top, 14)
    }
}

/// "Lands in Intake": a new card always starts there.
struct LandsInIntake: View {
    var body: some View {
        Label("Lands in Intake", systemImage: BoardStage.intake.symbol).font(.system(size: 11.5)).fixedSize()
            .help("A new card starts in Intake; Approve and Start move it on")
    }
}

/// The 1 pt rule between the header's right-hand items.
struct TaskSheetRule: View {
    var body: some View { Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1, height: 14) }
}

/// The title: 20 pt bold, up to three lines, and a caption under it.
struct TaskSheetTitle<Caption: View>: View {
    let prompt: String
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    /// Quick Capture's tokens read in the title, each a chip after it while you type.
    var tokens: [String] = []
    var onSubmit: () -> Void = {}
    @ViewBuilder var caption: () -> Caption

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                TextField(prompt, text: $text, axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 20, weight: .bold)).lineLimit(1...3)
                    .focused(focused)
                    .onSubmit(onSubmit)
                ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                    Text(token).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(SettingsTheme.accent)
                        .padding(.horizontal, 6).padding(.vertical, 1.5).background(SettingsTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 5)).fixedSize()
                        .accessibilityLabel("Token \(token)")
                }
            }
            caption().font(.system(size: 11.5)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 18).padding(.top, 10)
    }
}

/// "From a template" in the sheet's head: an accent link that opens the templates' list.
struct TemplateLink<List: View>: View {
    @ViewBuilder let list: (_ close: @escaping () -> Void) -> List
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 4) { Image(systemName: "square.on.square").font(.system(size: 10.5)); Text("From a template") }
                .font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
        }
        .buttonStyle(.plain).help("Fill the task from a template")
        .popover(isPresented: $open, arrowEdge: .bottom) { list { open = false } }
    }
}

// MARK: - The chips

/// Priority: its glyph and name, Urgent in red; the board's list.
struct PriorityFieldChip: View {
    @Binding var priority: BoardPriority
    var help = "Priority (1–4, 0)"

    var body: some View {
        TaskFieldChip(height: 26, help: help) {
            PriorityGlyph(priority: priority)
            Text(priority.label).fontWeight(priority == .urgent ? .semibold : .regular)
                .foregroundStyle(priority == .urgent ? InspectorInk.removed : priority == .none ? Color.secondary : Color.primary)
        } editor: { close in
            PopoverList(title: "Priority", rows: TaskWords.priorityRows(), chosen: priority.rawValue, width: 230) { id in
                if let p = BoardPriority(rawValue: id) { priority = p }
                close()
            }
        }
    }
}

/// Project: its dot and name; the board's projects.
struct ProjectFieldChip: View {
    @Binding var project: UUID?
    let board: Board
    var help = "Project"

    var body: some View {
        TaskFieldChip(height: 26, help: help) {
            if let p = board.project(project) {
                Circle().fill(Color(hex: BoardPalette.hex(p.hue))).frame(width: 6, height: 6); Text(p.name)
            } else { Text("No project").foregroundStyle(.secondary) }
        } editor: { close in
            PopoverList(title: "Project", rows: [PopoverListRow(id: "none", title: "No project")]
                        + board.projects.filter { !$0.archived && !$0.paused }.map { PopoverListRow(id: $0.id.uuidString, title: $0.name, detail: $0.prefix) },
                        chosen: project?.uuidString ?? "none", width: 260) { id in
                project = UUID(uuidString: id)
                close()
            }
        }
    }
}

/// Type: how an agent is told to work it.
struct KindFieldChip: View {
    @Binding var kind: BoardTaskKind
    var help = "Type: how an agent is told to work it"

    var body: some View {
        TaskFieldChip(height: 26, help: help) {
            Image(systemName: kind.symbol).font(.system(size: 11)).foregroundStyle(.secondary); Text(kind.label)
        } editor: { close in
            PopoverList(title: "Type", rows: BoardTaskKind.allCases.map { PopoverListRow(id: $0.rawValue, title: $0.label, detail: $0.guidance, symbol: $0.symbol) },
                        chosen: kind.rawValue, width: 300) { id in
                if let k = BoardTaskKind(rawValue: id) { kind = k }
                close()
            }
        }
    }
}

/// Estimate, dim while there is none.
struct EstimateFieldChip: View {
    @Binding var estimate: Int?

    var body: some View {
        TaskFieldChip(height: 26, help: "Estimate") {
            Image(systemName: "timer").font(.system(size: 11)).foregroundStyle(.secondary)
            Text(estimate.map { BoardLogic.duration(minutes: $0) } ?? "Estimate").foregroundStyle(estimate == nil ? .secondary : .primary)
        } editor: { close in
            PopoverList(title: "Estimate", rows: [PopoverListRow(id: "none", title: "None")]
                        + TaskWords.estimates.map { PopoverListRow(id: "\($0)", title: BoardLogic.duration(minutes: $0)) },
                        chosen: estimate.map { "\($0)" } ?? "none", width: 220) { id in
                estimate = Int(id)
                close()
            }
        }
    }
}

/// Due: the words the sheet gives it (dim with none, red when due today or
/// past), and Due's list of days.
struct DueFieldChip: View {
    let text: String
    var set = true
    var urgent = false
    let today: String
    let chosen: String
    var help = "Due"
    let pick: (String) -> Void

    var body: some View {
        TaskFieldChip(height: 26, help: help) {
            Image(systemName: "flag").font(.system(size: 11)).foregroundStyle(.secondary)
            Text(text).fontWeight(urgent ? .semibold : .regular)
                .foregroundStyle(urgent ? InspectorInk.removed : set ? Color.primary : Color.secondary)
        } editor: { close in
            PopoverList(title: "Due", rows: TaskWords.dueRows(today: today), chosen: chosen, width: 220) { id in
                pick(id)
                close()
            }
        }
    }
}

/// Labels as pills, a + after them; a comma separated field to edit.
struct LabelsFieldChip: View {
    @Binding var labels: [String]
    var help = "Labels"
    @State private var text = ""

    var body: some View {
        TaskFieldChip(height: 26, help: help) {
            if labels.isEmpty {
                Image(systemName: "tag").font(.system(size: 11)).foregroundStyle(.secondary); Text("Labels").foregroundStyle(.secondary)
            } else {
                ForEach(labels.prefix(4), id: \.self) { l in
                    InspectorPill(text: l, fill: Color.primary.opacity(0.05), ink: .secondary, size: 10.5, weight: .regular, horizontal: 7, radius: 9)
                }
                Image(systemName: "plus").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
            }
        } editor: { close in
            VStack(alignment: .leading, spacing: 8) {
                Text("Labels").font(.system(size: 12, weight: .semibold))
                TextField("Comma separated", text: $text).textFieldStyle(.roundedBorder)
                    .onSubmit { labels = NewTaskSheet.labels(from: text); close() }
                Text("↩ to keep").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .font(.system(size: 12)).padding(14).frame(width: 260)
            .onAppear { text = labels.joined(separator: ", ") }
        }
    }
}

// MARK: - The body

/// Description: the heading with a caption at its right, and the markdown in
/// a bordered box.
struct TaskSheetDescription: View {
    @Binding var text: String
    var prompt = "What it is, and what done looks like"
    let caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TaskHeading(title: "Description") {
                Text(caption).font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            TextField(prompt, text: $text, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 12.5)).lineLimit(3...10)
                .padding(.horizontal, 11).padding(.vertical, 9)
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
        }
    }
}

// MARK: - The foot

/// One of the foot's buttons: its words, its keys, and when it can't.
struct TaskSheetAction {
    let title: String
    let keys: String
    var enabled = true
    var help = ""
    let run: () -> Void
}

/// The foot: what sits at the left, then esc · Cancel · a second action
/// (⌘⇧↩) · the primary (⌘↩).
struct TaskSheetFooter<Leading: View>: View {
    let cancel: () -> Void
    var secondary: TaskSheetAction? = nil
    let primary: TaskSheetAction
    @ViewBuilder var leading: () -> Leading

    var body: some View {
        HStack(spacing: 10) {
            leading()
            Spacer()
            InspectorKeycap(keys: "esc")
            Button("Cancel", action: cancel).buttonStyle(InspectorButtonStyle(tone: .grey, height: 28))
            if let secondary {
                Button(action: secondary.run) { HStack(spacing: 6) { Text(secondary.title); InspectorKeycap(keys: secondary.keys) } }
                    .buttonStyle(InspectorButtonStyle(tone: .grey, height: 28))
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .disabled(!secondary.enabled)
                    .help(secondary.help)
            }
            Button(action: primary.run) { HStack(spacing: 6) { Text(primary.title); InspectorKeycap(keys: primary.keys, onAccent: true) } }
                .buttonStyle(InspectorButtonStyle(tone: .primary, height: 28))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!primary.enabled)
                .help(primary.help)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .overlay(alignment: .top) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
    }
}
