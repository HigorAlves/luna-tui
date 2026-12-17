import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// The session's facts, label and value, in a fixed order.
enum SessionFacts {
    struct Row: Identifiable, Equatable { let label: String, value: String; var id: String { label } }

    nonisolated static func rows(for s: AgentSession, task: AgentTask?) -> [Row] {
        let chosen = s.chosenModel.map { c in s.models.first { $0.id == c }?.label ?? c }
        let model = [chosen, s.model].compactMap { $0 }.joined(separator: " · ")
        return [Row(label: "Agent", value: s.kind.displayName),
                Row(label: "Model", value: model.isEmpty ? "Default" : model),
                Row(label: "Mode", value: AgentComposer.modeChip(s.kind, mode: s.mode)),
                Row(label: "Context", value: task?.context.map { "\($0.percent) %" } ?? "—"),
                Row(label: "Cost", value: s.costUSD.map { String(format: "$%.2f", $0) } ?? "—"),
                Row(label: "Session id", value: s.agentSessionId ?? "—"),
                Row(label: "Folder", value: s.cwd.path)]
    }

    /// The raw CLI, resumed on the same session, for the user's terminal.
    nonisolated static func terminalCommand(for s: AgentSession) -> String? {
        guard let id = s.agentSessionId else { return nil }
        let resume = s.kind == .claudeCode ? "claude --resume \(id)" : "codex resume \(id)"
        return "cd '\(s.cwd.path)' && \(resume)"
    }

    /// The footer's caption: "claude --resume 8f2c…".
    nonisolated static func shortResume(for s: AgentSession) -> String? {
        guard let id = s.agentSessionId else { return nil }
        let short = id.count > 6 ? String(id.prefix(4)) + "…" : id
        return s.kind == .claudeCode ? "claude --resume \(short)" : "codex resume \(short)"
    }

    /// Under the agent's name: "Opus 5.5 · High effort · Standard".
    nonisolated static func identity(for s: AgentSession) -> String {
        let model = s.chosenModel.map { c in s.models.first { $0.id == c }?.label ?? c } ?? s.model ?? "Default model"
        var parts = [model]
        if let e = s.effort, !e.isEmpty, e != "default" { parts.append(e.prefix(1).uppercased() + e.dropFirst() + " effort") }
        parts.append(AgentComposer.modeChip(s.kind, mode: s.mode))
        return parts.joined(separator: " · ")
    }

    /// "2 packs · about 30% fewer tokens", or "Off".
    nonisolated static func saver(_ state: TokenSaver.State) -> String {
        let on = TokenSaver.active(state.packs)
        guard !on.isEmpty else { return "Off" }
        return "\(on.count) pack\(on.count == 1 ? "" : "s") · about \(TokenSaver.estimate(on, level: state.level))% fewer tokens"
    }

    /// The prompts the user sent, each a turn.
    nonisolated static func turns(_ messages: [AgentMessage]) -> Int {
        Turn.split(messages).filter { $0.prompt != nil }.count
    }

    /// "10:12 · 2 turns": when its first tool ran, and how many turns; nil before either.
    nonisolated static func started(_ messages: [AgentMessage]) -> String? {
        let first = messages.compactMap { $0.tool?.startedAt }.min()
        let n = turns(messages)
        var parts: [String] = []
        if let first { parts.append(first.formatted(date: .omitted, time: .shortened)) }
        if n > 0 { parts.append("\(n) turn\(n == 1 ? "" : "s")") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The folder with the home folder as "~".
    nonisolated static func folder(_ url: URL, home: String = NSHomeDirectory()) -> String {
        let path = url.standardizedFileURL.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

/// Changes · PR · Shell · Session, beside the thread (the session study's
/// inspector): underline tabs with their counts as pills; rows of our own,
/// never a stock `List`, whose selection goes grey when the window is not key.
struct AgentInspector: View {
    @Environment(SessionGitContext.self) private var gitContext
    @Environment(IslandState.self) private var islandState
    var featureFlags: FeatureFlags = .shared
    @Environment(AgentSessionStore.self) private var sessionStore
    @Environment(ReviewTray.self) private var reviewTray
    let session: AgentSession
    /// Puts a job in the composer, for the PR and Shell tabs' actions; nothing is sent.
    var onDraft: (String) -> Void = { _ in }
    /// Sends a review where the user chose; the window does it, so a fork
    /// opens there. True once it was sent; the window says why when not.
    var onReview: (String, ReviewDestination) async -> Bool = { _, _ in true }
    /// Forks the session; the window selects the copy.
    var onFork: () -> Void = {}
    /// Rename: the window edits the name in the top bar.
    var onRename: () -> Void = {}
    /// Use auto name: the user's name goes, Claude Code's (or the first prompt's) comes back.
    var onAutoName: () -> Void = {}
    @Environment(InspectorSelection.self) private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tab: InspectorTab
    /// The tabs shown so far: each is built on its first visit and kept.
    @State private var visited: Set<InspectorTab> = []
    @State private var scope = ChangeScope.session
    @State private var shellFilter = ShellLog.Filter.all
    @State private var copied = false
    @State private var copiedId = false
    /// The session's pull request, read when the inspector opens and on refresh.
    @State private var pullRequest: SessionPullRequest?
    @State private var pullLoad = 0
    /// The underline slides from the tab that had it to the one picked.
    @Namespace private var underline

    init(session: AgentSession, tab: InspectorTab = .changes, pullRequest: SessionPullRequest? = nil,
         onDraft: @escaping (String) -> Void = { _ in }, onReview: @escaping (String, ReviewDestination) async -> Bool = { _, _ in true },
         onFork: @escaping () -> Void = {}, onRename: @escaping () -> Void = {}, onAutoName: @escaping () -> Void = {}) {
        self.session = session
        self.onDraft = onDraft
        self.onReview = onReview
        self.onFork = onFork
        self.onRename = onRename
        self.onAutoName = onAutoName
        _tab = State(initialValue: tab)
        _pullRequest = State(initialValue: pullRequest)
    }

    /// What the pull request is read again for: a new link, a new branch, a refresh.
    private var pullKey: String {
        "\(session.id)|\(session.linkedPullRequest?.absoluteString ?? "")|\(branch ?? "")|\(pullLoad)"
    }

    /// The session opened or linked this pull request; otherwise it is only its branch's.
    private var pullIsOwn: Bool { SessionPullRequest.isOwn(pullRequest, linked: session.linkedPullRequest) }

    private var branch: String? { session.agentSessionId.flatMap { gitContext.contexts[$0]?.branch } }

    private var task: AgentTask? {
        guard let id = session.agentSessionId else { return nil }
        return islandState.tasks.first { $0.id == "claude_\(id)" }
    }
    private var tools: [ToolRecord] { session.messages.compactMap(\.tool) }

    /// The session's docs, the plan waiting on you first.
    private var docs: [SessionDoc] {
        SessionDocs.collect(session.messages, root: session.cwd, pendingPlan: session.pendingApproval?.plan)
    }

    var body: some View {
        let files = ChangedFiles.collect(tools).count
        let commands = ShellLog.rows(from: tools).count
        let docs = docs
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 20) {
                ForEach(InspectorTab.shown(pullRequest: pullRequest,
                                           processes: featureFlags.isOn(.sessionsPro) ? session.processes.count : 0), id: \.self) { t in
                    tabButton(t, count: t.count(changes: files, commands: commands, docs: docs.count,
                                                running: session.processes.filter { $0.status == .running }.count))
                }
                Spacer()
            }
            .frame(height: 52, alignment: .bottom)
            .padding(.horizontal, 16)
            .animation(Motion.select(reduceMotion), value: tab)
            // Opaque and in front of the tab below, which may draw upward.
            .background(SettingsTheme.page)
            .zIndex(1)
            Divider()
            // Each tab is built the first time it is shown and then kept: a
            // switch only changes which one is visible and takes clicks, so
            // nothing is rebuilt and a tab keeps its scroll and its open
            // comment (an `if`/`switch` gives every switch a new identity).
            // No transition: inside this column an opacity transition never
            // finished, leaving a blank tab.
            ZStack(alignment: .top) {
                ForEach(InspectorTab.allCases.filter { visited.contains($0) || $0 == tab }, id: \.self) { t in
                    let shown = t == tab
                    content(for: t, docs: docs)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .opacity(shown ? 1 : 0)
                        .allowsHitTesting(shown)
                        .accessibilityHidden(!shown)
                        .zIndex(shown ? 1 : 0)
                }
            }
            // A scroll view draws past its frame toward the window's top;
            // clipped, it can't cover the tab strip or take its clicks.
            .clipped()
            .onChange(of: tab, initial: true) { _, t in visited.insert(t) }
            // The Session tab asks a live Claude run what fills its context, once as it opens.
            .task(id: tab) { if tab == .session { await sessionStore.askContext(session.id) } }
        }
        .onChange(of: selection.path) { _, p in if p != nil { tab = .changes } }
        // The thread's plan card opens it here, in Docs.
        .onChange(of: selection.doc, initial: true) { _, d in if d != nil { tab = .docs } }
        .task(id: pullKey) {
            // Once per open, link, branch or refresh: never polled.
            let found = await SessionPullRequest.load(link: session.linkedPullRequest, folder: session.cwd)
            // What this read found, even nothing; the test host reads nothing,
            // so a pull request handed in for a snapshot is kept there.
            if found != nil || !HookServer.isTestHost { pullRequest = found }
            if tab == .pull, pullRequest?.isOpen != true { tab = .changes }
        }
    }

    @ViewBuilder private func content(for tab: InspectorTab, docs: [SessionDoc]) -> some View {
        switch tab {
        case .changes: changes
        case .docs: DocsTab(session: session, docs: docs, onReview: onReview)
        case .pull:
            if let pr = pullRequest {
                PullRequestTab(pr: pr, session: session, own: pullIsOwn, onDraft: onDraft) { pullLoad += 1 }
            }
        case .shell: shell
        case .processes: ProcessesTab(session: session)
        case .session: facts
        }
    }

    private func tabButton(_ t: InspectorTab, count: Int?) -> some View {
        Button { tab = t } label: {
            InspectorTabLabel(title: t.title(pullRequest: pullRequest?.number, ownPullRequest: pullIsOwn), count: count,
                              dot: t == .pull ? pullRequest.map { Self.toneColor($0.tone) } : nil,
                              on: tab == t, underline: underline)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(tab == t ? .isSelected : [])
    }

    /// The PR tab's dot: grey while a draft, red when blocked, blue while checks run, green when it can go.
    @MainActor static func toneColor(_ tone: SessionPullRequest.Tone) -> Color {
        switch tone {
        case .draft: .secondary
        case .blocked: Color(hex: BotState.error.hex)
        case .running: Color(hex: BotState.working.hex)
        case .ready: Color(hex: BotState.finished.hex)
        }
    }

    // MARK: - Changes

    private var changes: some View {
        let scoped = scope.tools(session.messages)
        let folders = ChangeTree.folders(scoped, root: session.cwd)
        let all = folders.flatMap(\.files)
        let added = all.reduce(0) { $0 + $1.added }, removed = all.reduce(0) { $0 + $1.removed }
        return VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Text("\(all.count) file\(all.count == 1 ? "" : "s")").font(.system(size: 13, weight: .semibold))
                    Text("+\(added)").font(.system(size: 11.5, design: .monospaced)).foregroundStyle(InspectorInk.added)
                    Text("−\(removed)").font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(removed == 0 ? Color.secondary : InspectorInk.removed)
                    Spacer()
                    ThemedSegments(segments: ChangeScope.allCases.map { ThemedSegment(id: $0, label: $0.label) }, selection: $scope)
                        .fixedSize()
                }
                ProportionBar(share: ChangeSummary.addedShare(added: added, removed: removed), empty: added + removed == 0)
            }
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(folders) { folder in
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                            Text(folder.path.isEmpty ? session.cwd.lastPathComponent : folder.path)
                                .lineLimit(1).truncationMode(.head)
                        }
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        ForEach(folder.files) { fileRow($0) }
                    }
                    if all.isEmpty {
                        Text(scope == .session ? "No files changed yet." : "The last turn changed no files.")
                            .font(.system(size: 12)).foregroundStyle(.secondary).padding(10)
                    }
                }
                .padding(.horizontal, 8).padding(.bottom, 8)
            }
            .frame(maxHeight: 220)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            if let path = selection.path, let file = all.first(where: { $0.path == path }) {
                FileDiff(path: path, root: session.cwd, status: file.status,
                         edits: scoped.filter { $0.kind == .edit && $0.detail == path },
                         turns: FileHistory.turns(editing: path, in: session.messages),
                         notes: reviewTray.comments[session.id] ?? [],
                         onStep: { step in
                             guard let next = ChangeTree.neighbour(of: path, in: all, step: step) else { return nil }
                             return { selection.path = next }
                         },
                         onComment: { comment, now in
                             guard now else { reviewTray.add(comment, for: session.id); return }
                             Task {
                                 // Not sent: it waits in the tray, not lost.
                                 if await !onReview(DiffReview.message([comment], root: session.cwd, to: .now), .now) {
                                     reviewTray.add(comment, for: session.id)
                                 }
                             }
                         },
                         onTakeBack: { reviewTray.remove($0.id, for: session.id) })
                    .id(path)
            } else {
                Text(all.isEmpty ? "" : "Pick a file to see its changes.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.background)
            }
            // The review being gathered sits at the foot while it holds a comment.
            ReviewFoot(session: session, onReview: onReview)
        }
    }

    private func fileRow(_ f: ChangeTree.File) -> some View {
        let on = selection.path == f.path
        let blocks = ChangedFiles.blocks(added: f.added, removed: f.removed)
        return Button { selection.path = f.path } label: {
            HStack(spacing: 8) {
                Text(f.status.rawValue)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(f.status == .added ? InspectorInk.added : InspectorInk.approval)
                    .frame(width: 12)
                    .help(f.status == .added ? "Added" : "Modified")
                Text(f.name).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 6)
                Text("+\(f.added)").foregroundStyle(f.added == 0 ? Color.secondary : InspectorInk.added)
                Text("−\(f.removed)").foregroundStyle(f.removed == 0 ? Color.secondary : InspectorInk.removed)
                HStack(spacing: 1.5) {
                    ForEach(0..<5, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 1)
                            .fill(i < blocks.added ? InspectorInk.state(.finished)
                                  : i < blocks.added + blocks.removed ? InspectorInk.state(.error) : Color.primary.opacity(0.1))
                            .frame(width: 5, height: 5)
                    }
                }
                .accessibilityHidden(true)
            }
            .font(.system(size: 11, design: .monospaced))
            .padding(.leading, 24).padding(.trailing, 8).padding(.vertical, 6)
            .background(on ? SettingsTheme.accent.opacity(0.12) : .clear, in: .rect(cornerRadius: 7, style: .continuous))
            .foregroundStyle(Color.primary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(f.path)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: - Shell

    private var shell: some View {
        let rows = ShellLog.rows(from: tools)
        let counts = ShellLog.counts(rows)
        let shown = shellFilter.apply(rows)
        return VStack(spacing: 0) {
            if !rows.isEmpty {
                HStack {
                    ThemedSegments(segments: [ThemedSegment(id: ShellLog.Filter.all, label: "All \(counts.all)"),
                                              ThemedSegment(id: ShellLog.Filter.failed, label: "Failed \(counts.failed)")],
                                   selection: $shellFilter)
                        .fixedSize()
                    Spacer()
                    let total = ShellLog.total(rows)
                    if total > 0 { Text("Total \(ShellLog.duration(total))").font(.system(size: 11)).foregroundStyle(.secondary) }
                }
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 6)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(shown) { row in ShellRow(row: row, onAskToFix: { onDraft(ShellLog.fixJob(row)) }) }
                    if shown.isEmpty {
                        Text(rows.isEmpty ? "No commands run yet." : "No command failed.")
                            .font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 20)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
            }
            .animation(Motion.fade(reduceMotion), value: shellFilter)
            Divider()
            HStack {
                Text("Newest last").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
    }

    // MARK: - Session

    private var facts: some View {
        let meters = SessionMeters.meters(contextUsed: session.contextUsed, contextWindow: session.contextWindow,
                                          limits: task != nil || session.kind == .claudeCode ? islandState.rateLimits : [])
        let pro = featureFlags.isOn(.sessionsPro)
        // The fuller tab's breakdown says the context; the meter would say it twice.
        let context = pro && SessionDetailsCards.breakdown(session) != nil ? nil : meters.first { $0.id == "context" }
        let limits = meters.filter { $0.id != "context" }
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    identity
                    if pro { SessionDetailsCards(session: session) }
                    if context != nil || session.costUSD != nil {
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
                            if context != nil, session.costUSD != nil { Divider().opacity(0.6) }
                            if let cost = session.costUSD {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    heading("Cost")
                                    Spacer()
                                    Text(String(format: "$%.2f", cost)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                                    Text("this session").font(.system(size: 11.5)).foregroundStyle(.secondary)
                                }
                                .help("What this session has cost, as the agent counts it")
                            }
                        }
                        .inspectorCard(padding: EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
                    }
                    if session.kind == .claudeCode || !limits.isEmpty {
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
            footer
        }
    }

    private var identity: some View {
        let state = session.status.botState
        return HStack(spacing: 12) {
            HarnessLogo(kind: session.kind, size: 20)
                .frame(width: 36, height: 36)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(session.kind.displayName).font(.system(size: 13, weight: .semibold))
                Text(SessionFacts.identity(for: session)).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            HStack(spacing: 6) {
                Circle().fill(InspectorInk.state(state)).frame(width: 6, height: 6)
                Text(session.status.label)
            }
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(InspectorInk.ink(state))
            .padding(.horizontal, 9).frame(height: 22)
            .background(InspectorInk.state(state).opacity(0.16), in: Capsule())
            .fixedSize()
        }
        .padding(.horizontal, 2)
    }

    private var workspace: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading("Workspace").padding(.bottom, 6)
            factRow("Name") {
                HStack(spacing: 6) {
                    Text(session.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    if !session.renamed {
                        InspectorPill(text: "AUTO", fill: Color.primary.opacity(0.06), ink: .secondary)
                            .help("Claude Code names it from the work, until you name it")
                    }
                }
            } trailing: {
                Button("Rename", action: onRename).buttonStyle(InspectorButtonStyle(tone: .grey, height: 24, size: 11.5))
            }
            if let origin = SessionName.origin(renamed: session.renamed, auto: session.autoTitle, title: session.title) {
                factRow("") {
                    Text(origin).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                } trailing: {
                    Button("Use auto name", action: onAutoName)
                        .buttonStyle(InspectorButtonStyle(tone: .plain, height: 24, size: 11.5, ink: SettingsTheme.accent))
                }
            }
            factRow("Folder") {
                Text(SessionFacts.folder(session.cwd)).font(.system(size: 11.5, design: .monospaced))
                    .lineLimit(1).truncationMode(.head).help(session.cwd.path)
            } trailing: {
                iconButton("arrow.up.right.square", help: "Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([session.cwd])
                }
            }
            if let branch {
                factRow("Branch") { Text(branch).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.middle) }
            }
            if let link = pullRequest?.url ?? session.linkedPullRequest {
                factRow(pullIsOwn ? "Pull request" : "Branch PR") {
                    Button { NSWorkspace.shared.open(link) } label: {
                        Text(pullRequest.map { "#\($0.number) · \($0.title)" } ?? link.lastPathComponent)
                            .lineLimit(1).foregroundStyle(SettingsTheme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }
            Divider().opacity(0.6).padding(.vertical, 6)
            heading("Run").padding(.bottom, 6)
            factRow("Saver") { Text(SessionFacts.saver(session.saver)).lineLimit(1) }
            if let started = SessionFacts.started(session.messages) {
                factRow("Started") { Text(started).lineLimit(1) }
            }
            factRow("Session id") {
                Text(session.agentSessionId ?? "Not yet").font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(session.agentSessionId == nil ? .secondary : .primary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            } trailing: {
                if let id = session.agentSessionId {
                    iconButton(copiedId ? "checkmark" : "doc.on.doc", help: "Copy the session id") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(id, forType: .string)
                        copiedId = true
                    }
                }
            }
        }
        .inspectorCard(padding: EdgeInsets(top: 10, leading: 14, bottom: 8, trailing: 14))
    }

    /// The everyday action first and widest; Fork beside it; the one that ends the session apart, last.
    private var footer: some View {
        let command = SessionFacts.terminalCommand(for: session)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    guard let command else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                    copied = true
                    TerminalOpener.open(for: nil)
                } label: {
                    Label(copied ? "Copied" : "Resume in terminal", systemImage: copied ? "checkmark" : "apple.terminal")
                }
                .buttonStyle(InspectorButtonStyle(tone: .primary, height: 28, fullWidth: true))
                .disabled(command == nil)
                .help("Copies the resume command and raises your terminal: paste and run")
                Button { onFork() } label: { Label("Fork", systemImage: "arrow.triangle.branch") }
                    .buttonStyle(InspectorButtonStyle(tone: .grey, height: 28))
                    .help("A new session with this conversation; this one is left alone")
            }
            HStack(spacing: 6) {
                if let short = SessionFacts.shortResume(for: session) {
                    HStack(spacing: 3) {
                        Text("Copies")
                        Text(short).font(.system(size: 11, design: .monospaced))
                        Text("and raises your terminal")
                    }
                    .lineLimit(1)
                } else {
                    Text("Resumable once the agent names the session")
                }
                Spacer(minLength: 4)
                Button("Close session") { sessionStore.close(session.id) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5)).foregroundStyle(InspectorInk.removed)
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
    }

    private func factRow<V: View, T: View>(_ label: String, @ViewBuilder value: @escaping () -> V,
                                           @ViewBuilder trailing: @escaping () -> T = { EmptyView() }) -> some View {
        InspectorFactRow(label: label, value: value, trailing: trailing)
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        InspectorIconButton(symbol: symbol, help: help, action: action)
    }
}

/// The summary's bar: the added share in green, the rest in red.
private struct ProportionBar: View {
    let share: Double
    let empty: Bool
    var body: some View {
        GeometryReader { g in
            HStack(spacing: 0) {
                if !empty {
                    Rectangle().fill(InspectorInk.state(.finished)).frame(width: g.size.width * share)
                    Rectangle().fill(InspectorInk.state(.error))
                }
            }
        }
        .frame(height: 4)
        .background(Color.primary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .accessibilityHidden(true)
    }
}

/// One command: a mark, the command, what it came to; a failure opens on
/// the end of its output, dark like a terminal, with what to do about it.
private struct ShellRow: View {
    let row: ShellLog.Row
    let onAskToFix: () -> Void
    @State private var open = false
    @State private var copied = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let failedTail = 5

    private var failed: Bool { !row.ok && !row.running }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            mark.padding(.top, 1)
            VStack(alignment: .leading, spacing: failed ? 6 : 2) {
                Button { if !failed { open.toggle() } } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text("$ ").foregroundStyle(.tertiary)
                            Text(row.command).lineLimit(failed ? nil : 1).truncationMode(.middle)
                                .fixedSize(horizontal: false, vertical: failed)
                        }
                        .font(.system(size: 11.5, design: .monospaced))
                        .lineSpacing(failed ? 2 : 0)
                        Text(row.meta())
                            .font(.system(size: 11, weight: failed ? .semibold : .regular))
                            .foregroundStyle(failed ? InspectorInk.removed : row.running ? InspectorInk.working : Color.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(row.command)
                if failed { failure } else { tail }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(failed ? AnyShapeStyle(.background) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            if failed { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(InspectorInk.state(.error).opacity(0.45)) }
        }
        .animation(Motion.fade(reduceMotion), value: open)
    }

    @ViewBuilder private var mark: some View {
        if row.running {
            Circle().strokeBorder(InspectorInk.state(.working), style: StrokeStyle(lineWidth: 1.5, dash: [2.5, 2]))
                .frame(width: 18, height: 18)
                .background(InspectorInk.state(.working).opacity(0.18), in: Circle())
        } else {
            let tone: BotState = row.ok ? .finished : .error
            Image(systemName: row.ok ? "checkmark" : "xmark").font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(InspectorInk.ink(tone))
                .frame(width: 18, height: 18)
                .background(InspectorInk.state(tone).opacity(0.17), in: Circle())
        }
    }

    /// A finished or running command: its last line, or all of it once opened.
    @ViewBuilder private var tail: some View {
        let shown = open ? row.output.split(whereSeparator: \.isNewline).map(String.init) : row.tail(1)
        if !shown.isEmpty {
            Text(shown.joined(separator: "\n"))
                .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary)
                .lineLimit(open ? nil : 1).truncationMode(.tail)
                .textSelection(.enabled)
                .padding(open ? 7 : 0)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(open ? Color.primary.opacity(0.04) : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
    }

    /// A failure: the end of its output in a dark block, then Copy, Show all and Ask to fix.
    private var failure: some View {
        let lines = row.output.split(whereSeparator: \.isNewline).map(String.init)
        let shown = open ? lines : Array(lines.suffix(Self.failedTail))
        let hidden = lines.count - shown.count
        return VStack(alignment: .leading, spacing: 6) {
            if !lines.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    if hidden > 0 { Text("⋯ \(hidden) lines").foregroundStyle(InspectorInk.terminalDim) }
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, line in
                        Text(line).foregroundStyle(ShellLog.alarming(line) ? InspectorInk.terminalAlarm : InspectorInk.terminalText)
                            .lineLimit(open ? nil : 1).truncationMode(.tail)
                    }
                }
                .font(.system(size: 10.5, design: .monospaced))
                .lineSpacing(2.5)
                .textSelection(.enabled)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(InspectorInk.terminal, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .environment(\.colorScheme, .dark)
            }
            HStack(spacing: 2) {
                if !lines.isEmpty {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(row.output, forType: .string)
                        copied = true
                    } label: { Label(copied ? "Copied" : "Copy output", systemImage: copied ? "checkmark" : "doc.on.doc") }
                        .buttonStyle(InspectorButtonStyle(tone: .plain, height: 22, size: 11))
                    if lines.count > Self.failedTail {
                        Button(open ? "Show the end" : "Show all \(lines.count) lines") { open.toggle() }
                            .buttonStyle(InspectorButtonStyle(tone: .plain, height: 22, size: 11))
                    }
                }
                Spacer()
                Button("Ask to fix") { onAskToFix() }
                    .buttonStyle(InspectorButtonStyle(tone: .plain, height: 22, size: 11, ink: SettingsTheme.accent))
                    .help("Puts the job in the composer; it goes when you press Return")
            }
            .font(.system(size: 11))
        }
    }
}
