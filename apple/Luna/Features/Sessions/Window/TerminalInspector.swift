import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// What the inspector can say about a terminal session: only what the mod
/// reports, so facts and the names of commands and files, no output.
enum TerminalFacts {
    nonisolated static func rows(for task: AgentTask) -> [SessionFacts.Row] {
        [SessionFacts.Row(label: "Agent", value: "Claude Code, in the terminal"),
         SessionFacts.Row(label: "Model", value: task.model ?? "—"),
         SessionFacts.Row(label: "Mode", value: task.permissionMode.map { AgentComposer.modeChip(.claudeCode, mode: $0) } ?? "—"),
         SessionFacts.Row(label: "Context", value: task.context.map { "\($0.percent) %" } ?? "—"),
         SessionFacts.Row(label: "Cost", value: task.costUSD.map { String(format: "$%.2f", $0) } ?? "—"),
         SessionFacts.Row(label: "Session id", value: String(task.id.dropFirst("claude_".count))),
         SessionFacts.Row(label: "Folder", value: task.sessionCwd ?? "—"),
         SessionFacts.Row(label: "Terminal", value: task.terminalBundleId.map { Self.appName($0) } ?? "—")]
    }

    /// The commands the session ran, as the island's steps name them.
    nonisolated static func commands(from steps: [String]) -> [String] {
        steps.compactMap { $0.hasPrefix("Run · ") ? String($0.dropFirst("Run · ".count)) : nil }
    }

    /// The files the session edited or wrote, each once.
    nonisolated static func files(from steps: [String]) -> [String] {
        var seen: Set<String> = [], out: [String] = []
        for s in steps {
            for prefix in ["Edit · ", "Write · "] where s.hasPrefix(prefix) {
                let name = String(s.dropFirst(prefix.count))
                if seen.insert(name).inserted { out.append(name) }
            }
        }
        return out
    }

    nonisolated static func appName(_ bundleId: String) -> String {
        switch bundleId {
        case "com.mitchellh.ghostty": "Ghostty"
        case "com.googlecode.iterm2": "iTerm"
        case "com.apple.Terminal": "Terminal"
        case "net.kovidgoyal.kitty": "kitty"
        case "com.github.wez.wezterm": "WezTerm"
        case "org.alacritty": "Alacritty"
        case "com.microsoft.VSCode": "VS Code"
        default: bundleId
        }
    }
}

/// The state's word for the identity row's pill.
extension TerminalFacts {
    nonisolated static func stateLabel(_ state: BotState) -> String {
        switch state {
        case .working, .thinking, .searching: "Working"
        case .approval: "Needs approval"
        case .question: "Needs an answer"
        case .error: "Error"
        case .finished: "Finished"
        default: "Idle"
        }
    }

    /// "In Ghostty · Opus · Accept edits": where it runs and how.
    nonisolated static func identity(for task: AgentTask) -> String {
        [task.terminalBundleId.map { "In " + appName($0) } ?? "In your terminal",
         task.model, task.permissionMode.map { AgentComposer.modeChip(.claudeCode, mode: $0) }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// The inspector's tabs for a terminal session: no PR tab (no session of
    /// Luna's opened or linked one) and never a diff: the mod sends names only.
    nonisolated static let tabs: [InspectorTab] = [.changes, .shell, .session]
}

/// Changes · Shell · Session for a session seen through the mod, drawn as the
/// session inspector is (docs/design/agents/agents-page.html), within what the mod
/// forwards: the names of the files and commands, and the session's facts.
/// No diff, no output, no exit: a tool's response never leaves Claude Code.
struct TerminalInspector: View {
    @Environment(IslandState.self) private var islandState
    let task: AgentTask
    @State private var tab: InspectorTab
    @State private var copiedId = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var underline

    init(task: AgentTask, initialTab: InspectorTab = .session) {
        self.task = task
        _tab = State(initialValue: initialTab)
    }

    private var files: [String] { TerminalFacts.files(from: task.steps) }
    private var commands: [String] { TerminalFacts.commands(from: task.steps) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 20) {
                ForEach(TerminalFacts.tabs, id: \.self) { t in
                    Button { tab = t } label: {
                        InspectorTabLabel(title: t.title(), count: t == .changes ? files.count : t == .shell ? commands.count : nil,
                                          on: tab == t, underline: underline)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(tab == t ? .isSelected : [])
                }
                Spacer()
            }
            .frame(height: 52, alignment: .bottom)
            .padding(.horizontal, 16)
            .animation(Motion.select(reduceMotion), value: tab)
            .background(SettingsTheme.page)
            .zIndex(1)
            Divider()
            Group {
                switch tab {
                case .changes: names(files, symbol: "doc.text", empty: "No files changed yet.")
                case .shell: names(commands, symbol: "terminal", empty: "No commands run yet.", prompt: true)
                default: facts
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipped()
        }
    }

    // MARK: - Changes and Shell: names only

    private func names(_ items: [String], symbol: String, empty: String, prompt: Bool = false) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        HStack(spacing: 8) {
                            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 14)
                            if prompt { Text("$").foregroundStyle(.tertiary) }
                            Text(item).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                        }
                        .font(.system(size: 12, design: prompt ? .monospaced : .default))
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .help(item)
                    }
                    if items.isEmpty {
                        Text(empty).font(.system(size: 12)).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.top, 24)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 8)
            }
            Divider()
            Label("Names only: the mod forwards no diffs or output from a terminal session", systemImage: "eye")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.vertical, 10)
        }
    }

    // MARK: - Session

    private var facts: some View {
        let meters = SessionMeters.meters(contextUsed: task.context?.tokens, contextWindow: task.context?.window,
                                          limits: islandState.rateLimits)
        let context = meters.first { $0.id == "context" }
        let limits = meters.filter { $0.id != "context" }
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    identity
                    if context != nil || task.costUSD != nil {
                        VStack(alignment: .leading, spacing: 10) {
                            if let context {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    heading("Context")
                                    Spacer()
                                    Text("\(context.percent)%").font(.system(size: 18, weight: .semibold)).monospacedDigit()
                                    Text(context.detail).font(.system(size: 11.5)).foregroundStyle(.secondary).monospacedDigit()
                                }
                                InspectorMeter(fraction: context.fraction, warn: context.warn)
                            }
                            if context != nil, task.costUSD != nil { Divider().opacity(0.6) }
                            if let cost = task.costUSD {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    heading("Cost")
                                    Spacer()
                                    Text(String(format: "$%.2f", cost)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                                    Text("this session").font(.system(size: 11.5)).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .inspectorCard(padding: EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
                    }
                    Group {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .firstTextBaseline) {
                                heading("Plan limits")
                                Spacer()
                                if let at = islandState.rateLimitsMeasuredAt, !limits.isEmpty {
                                    Text(PlanLimits.asOf(at)).font(.system(size: 11)).foregroundStyle(.secondary)
                                        .help("Read from Claude Code's status line after a terminal session's turn")
                                }
                            }
                            if limits.isEmpty {
                                Text("Plan limits arrive after a turn in a terminal session, from Claude Code's status line.")
                                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            ForEach(limits) { m in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        Text(m.label).font(.system(size: 12))
                                        Spacer()
                                        Text("\(m.percent)%").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                                        if let resets = m.resets { Text(resets).font(.system(size: 11.5)).foregroundStyle(.secondary) }
                                    }
                                    InspectorMeter(fraction: m.fraction, warn: m.warn)
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                        .inspectorCard(padding: EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
                    }
                    workspace
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Button { TerminalOpener.open(for: task) } label: { Label("Open terminal", systemImage: "apple.terminal") }
                    .buttonStyle(InspectorButtonStyle(tone: .primary, height: 28, fullWidth: true))
                Text("Raises the terminal this session runs in. Luna follows it there; it does not run it.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
        }
    }

    private var identity: some View {
        HStack(spacing: 12) {
            HarnessLogo(kind: .claudeCode, size: 20)
                .frame(width: 36, height: 36)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text("Claude Code").font(.system(size: 13, weight: .semibold))
                Text(TerminalFacts.identity(for: task)).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            HStack(spacing: 6) {
                Circle().fill(InspectorInk.state(task.state)).frame(width: 6, height: 6)
                Text(TerminalFacts.stateLabel(task.state))
            }
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(InspectorInk.ink(task.state))
            .padding(.horizontal, 9).frame(height: 22)
            .background(InspectorInk.state(task.state).opacity(0.16), in: Capsule())
            .fixedSize()
        }
        .padding(.horizontal, 2)
    }

    private var workspace: some View {
        let id = String(task.id.dropFirst("claude_".count))
        return VStack(alignment: .leading, spacing: 0) {
            heading("Workspace").padding(.bottom, 6)
            if let cwd = task.sessionCwd {
                InspectorFactRow(label: "Folder") {
                    Text(SessionFacts.folder(URL(fileURLWithPath: cwd))).font(.system(size: 11.5, design: .monospaced))
                        .lineLimit(1).truncationMode(.head).help(cwd)
                } trailing: {
                    InspectorIconButton(symbol: "arrow.up.right.square", help: "Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cwd)])
                    }
                }
            }
            InspectorFactRow(label: "Terminal") {
                Text(task.terminalBundleId.map(TerminalFacts.appName) ?? "Unknown").lineLimit(1)
            }
            InspectorFactRow(label: "Session id") {
                Text(id).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            } trailing: {
                InspectorIconButton(symbol: copiedId ? "checkmark" : "doc.on.doc", help: "Copy the session id") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(id, forType: .string)
                    copiedId = true
                }
            }
        }
        .inspectorCard(padding: EdgeInsets(top: 10, leading: 14, bottom: 8, trailing: 14))
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
    }
}
