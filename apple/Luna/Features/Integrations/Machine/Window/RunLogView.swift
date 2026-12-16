#if !APPSTORE
import AppKit
import LunaDesign
import LunaMachine
import SwiftUI
import BuddyEngine

/// A ticket's runs and the log of one, in a sheet: from the Floor, the Ticket
/// Machine, a ticket's page. Any screen may put it up; it holds nothing once closed.
struct RunLogSheet: View {
    let task: String
    let title: String
    let client: () -> MachineClient
    /// The run to open on; the newest one otherwise.
    var run: String? = nil
    let onClose: () -> Void
    @State private var runs: [TaskRun] = []
    @State private var problem: String?
    @State private var model: RunLogModel?
    @State private var picking = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 8)
                if let model {
                    ComposerChip(open: picking, help: "Another run of it", action: { picking.toggle() }) { Text(model.run.label) }
                        .popover(isPresented: $picking, arrowEdge: .bottom) {
                            PopoverList(title: "Runs", rows: runs.reversed().map { PopoverListRow(id: $0.id, title: $0.label, detail: $0.status) }, chosen: model.run.id, width: 280,
                                        onPick: { id in picking = false; if let run = runs.first(where: { $0.id == id }) { show(run) } }) { EmptyView() }
                        }
                }
                Button(action: onClose) { HStack(spacing: 6) { Text("Close"); InspectorKeycap(keys: "esc") } }.buttonStyle(InspectorButtonStyle(tone: .grey))
                    // The log's own esc, once there is one: it ends a find first.
                    .keyboardShortcut(model == nil ? .cancelAction : nil)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .overlay(alignment: .bottom) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
            if let model {
                RunLogView(model: model, onClose: onClose).id(model.run.id)
            } else {
                VStack(spacing: 6) {
                    if let problem {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(InspectorInk.approval)
                        Text(problem).multilineTextAlignment(.center)
                    } else {
                        Text("Reading…").foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 12.5)).padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 900, height: 600)
        .background(SettingsTheme.page).tint(SettingsTheme.accent)
        .task(id: task) { await read() }
        .onDisappear { model?.close() }
    }

    private func read() async {
        do {
            runs = try await client().taskRuns(task).runs
            guard let first = runs.first(where: { $0.id == run }) ?? runs.last(where: \.isRunning) ?? runs.last else {
                problem = "Nothing has run on it yet."
                return
            }
            show(first)
        } catch {
            if !Task.isCancelled { problem = MachineOpsDomain.words(error) }
        }
    }

    private func show(_ run: TaskRun) {
        model?.close()
        model = RunLogModel(task: task, run: run, client: client)
    }
}

/// The log itself: newest last, followed while it runs; find, pause, copy.
struct RunLogView: View {
    @Bindable var model: RunLogModel
    let onClose: () -> Void
    @State private var desk = KeyDesk()
    @State private var finding = false
    @State private var copied = false
    @State private var position = ScrollPosition(edge: .bottom)
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            bar
            if case .none(let why) = model.state {
                message(why)
            } else if model.buffer.lines.isEmpty {
                message(model.state == .ended ? "The run said nothing." : problem ?? "Reading…")
            } else {
                lines
            }
            KeyFooter(desk: desk)
        }
        .surfaceKeys(desk, KeySource([.surface(RunLogKeys.self, facts: { model.facts }, run: { a, _ in run(a) })]))
        .onAppear { model.open() }
        .onDisappear { model.close() }
    }

    private var problem: String? { if case .down(let why) = model.state { why } else { nil } }

    private var tone: BotState {
        switch model.state {
        case .live: .working
        case .ended: .finished
        case .down: .approval
        case .connecting, .paused, .none: .idle
        }
    }

    private var bar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Circle().fill(InspectorInk.state(tone)).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(model.line).monospacedDigit()
                if let problem, !model.buffer.lines.isEmpty { Text("· \(problem) It tries again by itself.").foregroundStyle(InspectorInk.approval).lineLimit(1) }
            }
            .font(.system(size: 11.5)).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if finding {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Find in the log", text: $model.query).textFieldStyle(.plain).focused($focused).frame(width: 160)
                        .onSubmit { model.walk(1) }
                        .onKeyPress(.escape) { endFind(); return .handled }
                    Text(model.found).foregroundStyle(.secondary).monospacedDigit()
                    InspectorIconButton(symbol: "chevron.up", help: "Match before") { model.walk(-1) }.disabled(model.matches.isEmpty)
                    InspectorIconButton(symbol: "chevron.down", help: "Next match") { model.walk(1) }.disabled(model.matches.isEmpty)
                }
                .font(.system(size: 12)).padding(.horizontal, 9).frame(height: 26)
                .background(SettingsTheme.tile, in: .rect(cornerRadius: 7, style: .continuous))
            }
            ForEach(desk.shown.rows.filter { RunLogKeys.action(of: $0.id).map { [.pause, .find, .copy].contains($0) } ?? false }) { row in
                Button { desk.fire(row) } label: {
                    HStack(spacing: 5) { Text(title(row)); InspectorKeycap(keys: row.keycap) }.fixedSize()
                }
                .buttonStyle(InspectorButtonStyle(tone: .grey, height: 24, size: 11.5)).disabled(!row.isOn).help(KeyRowLine.help(row))
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func title(_ row: KeyRow) -> String {
        switch RunLogKeys.action(of: row.id) {
        case .copy: copied ? "Copied" : "Copy"
        case .find: "Find"
        default: model.isPaused ? "Follow" : "Pause"
        }
    }

    private var lines: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                if model.buffer.dropped > 0 {
                    Text("⋯ \(model.buffer.dropped.formatted()) lines before").foregroundStyle(InspectorInk.terminalDim).padding(.bottom, 4)
                }
                ForEach(model.buffer.lines) { line in RunLogLineRow(line: line, found: model.matches.contains(line.n), current: model.match == line.n) }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 11, design: .monospaced))
        .background(InspectorInk.terminal)
        .environment(\.colorScheme, .dark)
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .onScrollPhaseChange { _, phase, context in
            // Read above the end, it stops following; back at the end, it follows again.
            guard phase == .idle else { return }
            let g = context.geometry
            model.follows = g.contentOffset.y + g.containerSize.height >= g.contentSize.height - 24
        }
        .onChange(of: model.buffer.last) { _, _ in if model.follows { position.scrollTo(edge: .bottom) } }
        .onChange(of: model.match) { _, n in if let n { withAnimation(Motion.follow(reduceMotion)) { position.scrollTo(id: n, anchor: .center) } } }
        .accessibilityLabel("The run's log")
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.system(size: 12.5)).foregroundStyle(InspectorInk.terminalDim).multilineTextAlignment(.center).padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(InspectorInk.terminal)
    }

    private func run(_ action: RunLogKeys.Action) {
        switch action {
        case .pause: model.togglePause()
        case .find:
            finding = true
            DispatchQueue.main.async { focused = true }
        case .next: model.walk(1)
        case .previous: model.walk(-1)
        case .copy:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(model.text, forType: .string)
            copied = true
        case .first:
            model.follows = false
            position.scrollTo(edge: .top)
        case .last:
            model.follows = true
            position.scrollTo(edge: .bottom)
        case .close: if finding { endFind() } else { onClose() }
        }
    }

    private func endFind() {
        finding = false
        focused = false
        model.query = ""
        desk.refocus()
    }
}

/// A line of the log: its number, its text; a match is lit.
private struct RunLogLineRow: View {
    let line: RunLogLine
    let found: Bool
    let current: Bool
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(line.n)").monospacedDigit().foregroundStyle(InspectorInk.terminalDim).frame(width: 46, alignment: .trailing)
            Text(verbatim: line.drawn).foregroundStyle(InspectorInk.terminalText).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(current ? InspectorInk.state(.approval).opacity(0.35) : found ? InspectorInk.state(.approval).opacity(0.14) : .clear)
        .id(line.n)
    }
}
#endif
