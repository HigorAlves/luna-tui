#if !APPSTORE
import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// "Runs on this Mac": the Luna repository folder, then Start, Stop and Update, each
/// with the exact command it runs; under them the last command's output, dark
/// as Shell draws it.
struct MachineLifecycleCard: View {
    @Bindable var lifecycle: MachineLifecycle
    var flash: (String) -> Void
    /// Something answers there: starting isn't what there is to do next.
    var answers = false
    @State private var refused: String?
    @State private var showAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsCard {
                folderRow
                row(.start, title: "Start", button: lifecycle.isProbing ? "Asking…" : "Start")
                row(.stop, title: "Stop", button: "Stop…")
                row(.update, title: "Update", button: "Update…")
            }
            if let cut = lifecycle.cut {
                Text("\(cut) was cut short when Luna quit; what it had started may still run.")
                    .font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(InspectorInk.state(.approval).opacity(0.13), in: .rect(cornerRadius: 10, style: .continuous))
                    .onAppear { lifecycle.saidCut() }
            }
            if let command = lifecycle.command { output(command) }
        }
        .sheet(isPresented: Binding(get: { lifecycle.asking != nil }, set: { if !$0 { lifecycle.putAway() } })) {
            MachineAskSheet(lifecycle: lifecycle)
        }
        .onChange(of: lifecycle.isRunning) { was, now in
            if was, !now, let command = lifecycle.command { AccessibilityNotification.Announcement("\(command.line): \(meta)").post() }
        }
    }

    private var folderRow: some View {
        ChatSettingsRow("Luna repository", hint: "Holds its Makefile", top: refused != nil || lifecycle.problem != nil) {
            VStack(alignment: .leading, spacing: 3) {
                Text(lifecycle.folder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "Not chosen")
                    .font(.system(size: 12, design: lifecycle.folder == nil ? .default : .monospaced))
                    .foregroundStyle(lifecycle.folder == nil ? .secondary : .primary)
                    .lineLimit(1).truncationMode(.middle)
                if let wrong = refused ?? lifecycle.problem.map(MachineFolder.sentence) {
                    Text(wrong).font(.system(size: 11)).foregroundStyle(InspectorInk.removed).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Button("Choose…", action: choose).buttonStyle(InspectorButtonStyle(tone: .grey)).disabled(!lifecycle.canChoose)
                .help(lifecycle.canChoose ? "Choose the Luna repository folder" : "Off: a command is under way")
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "The Luna repository folder: its Makefile starts and stops the Harness."
        panel.directoryURL = lifecycle.folder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        refused = lifecycle.choose(url)
        if refused == nil { flash("Folder chosen.") }
    }

    private func row(_ command: MachineCommand, title: String, button: String) -> some View {
        let off = lifecycle.off(command)
        return ChatSettingsRow(title, hint: off) {
            HStack(spacing: 4) {
                Text(command.line).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(off == nil ? .primary : .secondary)
                if let folder = lifecycle.folder {
                    InspectorIconButton(symbol: "doc.on.doc", help: "Copy \(command.line)") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command.copied(in: folder), forType: .string)
                        flash("Copied.")
                    }
                }
            }
            Spacer(minLength: 8)
            Button(button) {
                showAll = false
                Task { await lifecycle.press(command) }
            }
            // One primary in the card: what there is to do next.
            .buttonStyle(InspectorButtonStyle(tone: command == .start && !answers ? .primary : .grey))
            .disabled(off != nil || lifecycle.isProbing)
        }
    }

    // MARK: Output

    private static let tail = 8

    private func output(_ command: MachineCommand) -> some View {
        let lines = showAll ? lifecycle.output : Array(lifecycle.output.suffix(Self.tail))
        let hidden = lifecycle.dropped + lifecycle.output.count - lines.count
        let failed = !lifecycle.isRunning && !lifecycle.wasCancelled && lifecycle.ended != 0
        return HStack(alignment: .top, spacing: 10) {
            mark(failed: failed)
            VStack(alignment: .leading, spacing: 6) {
                Text("\(Text(verbatim: "$ ").foregroundStyle(.tertiary))\(Text(verbatim: command.line))")
                    .font(.system(size: 11.5, design: .monospaced))
                Text(meta).font(.system(size: 11, weight: failed ? .semibold : .regular))
                    .foregroundStyle(failed ? InspectorInk.removed : lifecycle.isRunning ? InspectorInk.working : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !lines.isEmpty { block(lines, hidden: hidden) }
                HStack(spacing: 2) {
                    if !lifecycle.output.isEmpty {
                        Button("Copy output") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(lifecycle.output.joined(separator: "\n"), forType: .string)
                            flash("Copied.")
                        }
                        .buttonStyle(InspectorButtonStyle(tone: .plain, height: 22, size: 11))
                        if lifecycle.output.count > Self.tail {
                            Button(showAll ? "Show the end" : "Show all \(lifecycle.output.count) lines") { showAll.toggle() }
                                .buttonStyle(InspectorButtonStyle(tone: .plain, height: 22, size: 11))
                        }
                    }
                    Spacer(minLength: 8)
                    if lifecycle.isRunning {
                        Text("Newest last").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        Button(lifecycle.isCancelling ? "Cancelling…" : "Cancel") { lifecycle.cancel() }
                            .buttonStyle(InspectorButtonStyle(tone: .grey, height: 22, size: 11, ink: InspectorInk.removed))
                            .disabled(lifecycle.isCancelling)
                            .help(lifecycle.isCancelling ? "Off: cancelling, a few seconds" : "Ends the command; what it had already started may keep running")
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SettingsTheme.card, in: .rect(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(failed ? InspectorInk.state(.error).opacity(0.45) : SettingsTheme.cardStroke))
    }

    private func block(_ lines: [String], hidden: Int) -> some View {
        let text = LazyVStack(alignment: .leading, spacing: 0) {
            if hidden > 0 { Text("⋯ \(hidden) lines").foregroundStyle(InspectorInk.terminalDim) }
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(verbatim: line).foregroundStyle(ShellLog.alarming(line) ? InspectorInk.terminalAlarm : InspectorInk.terminalText)
                    .lineLimit(showAll ? nil : 1).truncationMode(.tail)
            }
        }
        .font(.system(size: 10.5, design: .monospaced))
        .lineSpacing(2.5)
        .textSelection(.enabled)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        return Group {
            if showAll { ScrollView { text }.defaultScrollAnchor(.bottom).frame(height: 260) } else { text }
        }
        .background(InspectorInk.terminal, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private func mark(failed: Bool) -> some View {
        if lifecycle.isRunning {
            Circle().strokeBorder(InspectorInk.state(.working), style: StrokeStyle(lineWidth: 1.5, dash: [2.5, 2]))
                .frame(width: 18, height: 18)
                .background(InspectorInk.state(.working).opacity(0.18), in: Circle())
                .accessibilityLabel("Running")
        } else {
            let tone: BotState = failed ? .error : lifecycle.wasCancelled ? .idle : .finished
            Image(systemName: failed ? "xmark" : lifecycle.wasCancelled ? "stop.fill" : "checkmark").font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(lifecycle.wasCancelled ? Color.secondary : InspectorInk.ink(tone))
                .frame(width: 18, height: 18)
                .background(InspectorInk.state(tone).opacity(0.17), in: Circle())
                .accessibilityHidden(true)
        }
    }

    /// "Running · 42 lines", "exit 2 · 1 m 12 s · 48 lines", "Cancelled; what it had already started may keep running".
    private var meta: String {
        let count = lifecycle.output.count + lifecycle.dropped
        let lines = count == 0 ? nil : "\(count) line\(count == 1 ? "" : "s")"
        if lifecycle.isCancelling { return "Cancelling" }
        if lifecycle.isRunning { return ["Running", lines].compactMap { $0 }.joined(separator: " · ") }
        if let failure = lifecycle.failure { return failure }
        if lifecycle.wasCancelled { return "Cancelled; what it had already started may keep running" }
        let took = lifecycle.startedAt.flatMap { start in lifecycle.endedAt.map { Self.took($0.timeIntervalSince(start)) } }
        return [lifecycle.ended.map { "exit \($0)" }, took, lines].compactMap { $0 }.joined(separator: " · ")
    }

    /// "8 s", "1 m 12 s".
    nonisolated static func took(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        return s < 60 ? "\(s) s" : "\(s / 60) m \(s % 60) s"
    }
}

/// "Stop the Harness?": what runs there now, or why Luna doesn't know, then the
/// command. y alone answers it.
struct MachineAskSheet: View {
    let lifecycle: MachineLifecycle
    private static let listed = 6

    var body: some View {
        if let asking = lifecycle.asking {
            GitSheetFrame(title: Self.title(asking.command)) {
                switch asking.state {
                case .asking:
                    Text("Asking what is running…").foregroundStyle(.secondary)
                case .notAsked(let acts, let set):
                    Text("This folder's commands act on the Harness at \(acts). Luna is set to \(set), so it wasn't asked what runs there.")
                        .foregroundStyle(InspectorInk.approval).fixedSize(horizontal: false, vertical: true)
                case .answered(let answer):
                    Text(MachineLifecycle.words(answer)).foregroundStyle(Self.isKnown(answer) ? GitInk.strong : InspectorInk.approval)
                        .fixedSize(horizontal: false, vertical: true)
                    if case .runs(let tasks, _) = answer {
                        ForEach(Array(tasks.prefix(Self.listed).enumerated()), id: \.offset) { _, task in
                            Text(task).lineLimit(1).truncationMode(.tail).padding(.leading, 10)
                        }
                        if tasks.count > Self.listed { Text("and \(tasks.count - Self.listed) more").foregroundStyle(.secondary).padding(.leading, 10) }
                    }
                }
                HStack { Text("Runs").foregroundStyle(.secondary); Spacer(); Text(asking.command.line).font(.system(size: 11.5, design: .monospaced)) }
                if asking.command == .stop { HStack { Text("Data").foregroundStyle(.secondary); Spacer(); Text("Kept") } }
                YesNoButtons(verb: Self.verb(asking.command), off: asking.state == .asking ? "Off: asking first" : nil,
                             no: { lifecycle.putAway() }, yes: { lifecycle.confirm() })
            }
        }
    }

    static func isKnown(_ answer: MachineLifecycle.Answer) -> Bool {
        switch answer {
        case .silent: true
        case .runs(_, let unread): unread == 0
        case .answers, .unknown: false
        }
    }

    static func title(_ command: MachineCommand) -> String {
        switch command {
        case .start: "Start it over what is running?"
        case .stop: "Stop the Harness?"
        case .update: "Update the Harness?"
        }
    }

    static func verb(_ command: MachineCommand) -> String {
        switch command {
        case .start: "Start it"
        case .stop: "Stop the Harness"
        case .update: "Update it"
        }
    }
}
#endif
