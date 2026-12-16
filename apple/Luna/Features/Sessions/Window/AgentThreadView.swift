import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// One exchange: the prompt, what the agent did, what it said.
struct Turn: Identifiable, Equatable {
    let id: UUID
    var prompt: AgentMessage?
    var tools: [ToolRecord] = []
    var answer: AgentMessage?
    /// Assistant text before the final answer ("Looking."), shown inside the turn.
    var notes: [AgentMessage] = []
    /// The agent's thinking, drawn before the work and the reply (Labs: Session tools).
    var thoughts: [AgentMessage] = []
    /// Where the session changed course during or after the turn: dividers after it.
    var markers: [AgentMessage] = []
    /// Markers from before the first prompt: dividers above it.
    var leading: [AgentMessage] = []

    nonisolated static func split(_ messages: [AgentMessage]) -> [Turn] {
        var turns: [Turn] = []
        // Markers before anything else wait for the first turn: they open none of their own.
        var leading: [AgentMessage] = []
        for m in messages {
            if turns.isEmpty, m.role == .marker { leading.append(m); continue }
            if m.role == .user || turns.isEmpty {
                turns.append(Turn(id: m.id, prompt: m.role == .user ? m : nil, leading: turns.isEmpty ? leading : []))
            }
            switch m.role {
            case .user: break
            case .tool: if let t = m.tool { turns[turns.count - 1].tools.append(t) }
            case .thought: turns[turns.count - 1].thoughts.append(m)
            case .marker: turns[turns.count - 1].markers.append(m)
            case .assistant:
                if let previous = turns[turns.count - 1].answer { turns[turns.count - 1].notes.append(previous) }
                turns[turns.count - 1].answer = m
            }
        }
        if turns.isEmpty, let first = leading.first { turns.append(Turn(id: first.id, leading: leading)) }
        return turns
    }
}

/// "Worked 1 m 12 s · 3 files · 4 commands · 2 reads", or "Working · …"
/// while it runs: what the turn did, counted by kind. Each count carries
/// its glyph, as the session study draws it.
enum TurnLine {
    struct Part: Equatable, Sendable {
        /// The SF Symbol before the words; nil for the time.
        let symbol: String?
        let text: String
    }

    nonisolated static func parts(tools: [ToolRecord], summary: TurnSummary?) -> [Part] {
        var parts: [Part] = []
        if let ms = summary?.durationMs {
            let time = ms < 1000 ? String(format: "Worked %.1f s", Double(ms) / 1000)
                : ms < 60_000 ? "Worked \(ms / 1000) s" : "Worked \(ms / 60_000) m \(ms % 60_000 / 1000) s"
            parts.append(Part(symbol: nil, text: time))
        } else if !tools.isEmpty { parts.append(Part(symbol: nil, text: "Working")) }
        func count(_ n: Int, _ one: String, _ many: String, _ symbol: String) {
            if n > 0 { parts.append(Part(symbol: symbol, text: "\(n) \(n == 1 ? one : many)")) }
        }
        count(Set(tools.filter { $0.kind == .edit }.map(\.detail)).count, "file", "files", "pencil")
        count(tools.filter { $0.kind == .command }.count, "command", "commands", "terminal")
        count(tools.filter { $0.kind == .read }.count, "read", "reads", "doc")
        count(tools.filter { $0.kind == .other }.count, "other", "others", "wrench")
        return parts
    }

    /// The same line as words, for accessibility and tests.
    nonisolated static func text(tools: [ToolRecord], summary: TurnSummary?) -> String? {
        let parts = parts(tools: tools, summary: summary)
        return parts.isEmpty ? nil : parts.map(\.text).joined(separator: " · ")
    }
}

/// The files a turn touched, with their counts.
struct ChangedFiles {
    struct File: Identifiable, Equatable {
        let path: String
        var added = 0, removed = 0
        var id: String { path }
        var name: String { URL(fileURLWithPath: path).lastPathComponent }
        var folder: String { URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent }
    }
    nonisolated static func collect(_ tools: [ToolRecord]) -> [File] {
        var byPath: [String: File] = [:], order: [String] = []
        for t in tools where t.kind == .edit {
            let c = Diff.counts(t.diff)
            if byPath[t.detail] == nil { order.append(t.detail); byPath[t.detail] = File(path: t.detail) }
            byPath[t.detail]!.added += c.added
            byPath[t.detail]!.removed += c.removed
        }
        return order.compactMap { byPath[$0] }
    }

    /// "3 files changed", the counts summed.
    nonisolated static func line(_ files: [File]) -> (title: String, added: Int, removed: Int) {
        ("\(files.count) file\(files.count == 1 ? "" : "s") changed",
         files.reduce(0) { $0 + $1.added }, files.reduce(0) { $0 + $1.removed })
    }

    /// Five blocks, GitHub's way: how much of the change is added, how much removed.
    nonisolated static func blocks(added: Int, removed: Int) -> (added: Int, removed: Int) {
        let total = added + removed
        guard total > 0 else { return (0, 0) }
        // Either side, however small, keeps one block.
        let green = min(removed > 0 ? 4 : 5, max(added > 0 ? 1 : 0, Int((Double(added) * 5 / Double(total)).rounded())))
        return (green, removed > 0 ? 5 - green : 0)
    }
}

/// One tool call, collapsed to a line; expands to its output or its diff.
struct ToolRow: View {
    var featureFlags: FeatureFlags = .shared
    let record: ToolRecord
    /// Find in the thread: the words lit in the row and its output.
    var find: String? = nil
    /// Find stepped onto its output: the row opens.
    var reveal = false
    /// Open by the thread's level (Detailed), closed again by Normal; nil leaves it to the click.
    var forcedOpen: Bool? = nil
    /// A picture the agent read opens in Luna's viewer (Labs: Session tools); nil draws none.
    var onPicture: ((URL) -> Void)? = nil
    @State private var open = false
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A subagent under its call: what it does now, or what it ended with.
    nonisolated static func subagentLine(_ a: SubagentSnapshot) -> (symbol: String, text: String) {
        let tools = a.tools == 0 ? "" : " · \(a.tools) tool\(a.tools == 1 ? "" : "s")"
        switch a.status {
        case .running: return ("person.2", (a.activity.isEmpty ? a.name : a.activity) + tools)
        case .done:    return ("checkmark.circle", (a.lastText.split(whereSeparator: \.isNewline).first.map(String.init) ?? a.name) + tools)
        case .failed:  return ("exclamationmark.triangle", "Failed" + (a.lastText.isEmpty ? "" : " · \(a.lastText.prefix(80))"))
        }
    }

    nonisolated static func summary(_ r: ToolRecord) -> String {
        let meta = Self.meta(r)
        return meta.isEmpty ? r.label : "\(r.label)  \(meta)"
    }

    /// The verb and what it acted on: "Run · npm test" → ("Run", "npm test").
    nonisolated static func parts(_ label: String) -> (verb: String, object: String) {
        guard let range = label.range(of: " · ") else { return (label, "") }
        return (String(label[..<range.lowerBound]), String(label[range.upperBound...]))
    }

    /// What sits at the row's end: an edit's counts, a command's lines, or
    /// its exit status when it failed.
    nonisolated static func meta(_ r: ToolRecord) -> String {
        switch r.kind {
        case .edit:
            let c = Diff.counts(r.diff)
            return "+\(c.added) −\(c.removed)"
        case .command, .other:
            if r.isError { return r.exitCode.map { "exit \($0)" } ?? "failed" }
            guard r.finished, let out = r.output, !out.isEmpty else { return "" }
            let n = out.split(whereSeparator: \.isNewline).count
            return "\(n) line\(n == 1 ? "" : "s")"
        case .read:
            return ""
        }
    }

    /// How long it took, from a second on: "4 s", "1 m 12 s".
    nonisolated static func duration(_ r: ToolRecord) -> String? {
        guard let d = r.duration, d >= 1 else { return nil }
        let s = Int(d.rounded())
        return s < 60 ? "\(s) s" : "\(s / 60) m \(s % 60) s"
    }

    /// The row's glyph: a failure is a crossed circle whatever ran.
    nonisolated static func symbol(_ r: ToolRecord) -> String {
        if r.isError { return "xmark.circle" }
        switch r.kind {
        case .command: return "terminal"
        case .edit:    return "pencil"
        case .read:    return "doc"
        case .other:   return "wrench"
        }
    }

    var body: some View {
        let type = AgentTypography.current
        let (verb, object) = Self.parts(record.label)
        // A failure is red through the whole row, in the shade that reads on the page.
        let error = StatusPill.shade(BotState.error.hex)
        VStack(alignment: .leading, spacing: 4) {
            Button { open.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: Self.symbol(record)).font(.system(size: 12))
                        .foregroundStyle(record.isError ? AnyShapeStyle(error) : AnyShapeStyle(.tertiary)).frame(width: 14)
                    Text(verb).font(.system(size: type.body - 1))
                        .foregroundStyle(record.isError ? AnyShapeStyle(error) : AnyShapeStyle(.secondary))
                    Text(FindHighlight.apply(AttributedString(object), query: find).text).font(.system(size: type.body - 1.5, design: .monospaced))
                        .foregroundStyle(record.isError ? AnyShapeStyle(error) : AnyShapeStyle(.primary))
                        .lineLimit(1).truncationMode(.middle)
                    if !record.finished || record.subagent?.status == .running { ProgressView().controlSize(.mini) }
                    Spacer(minLength: 8)
                    // How long it ran, only under the pointer: the row stays quiet.
                    if hovering, let d = Self.duration(record) {
                        Text(d).font(.system(size: type.body - 2).monospacedDigit()).foregroundStyle(.tertiary)
                            .transition(.opacity)
                    }
                    metaView
                }
                .frame(height: 26)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(record.detail)
            if let onPicture, let url = SessionPictures.readImage(record) {
                ImageThumbnails(images: [url], onOpen: onPicture).padding(.leading, 22)
            }
            if let agent = record.subagent {
                if featureFlags.isOn(.sessionsPro) {
                    SubagentLane(record: record, agent: agent)
                } else {
                    let line = Self.subagentLine(agent)
                    Label(line.text, systemImage: line.symbol).font(.system(size: type.small)).lineLimit(1)
                        .foregroundStyle(agent.status == .failed ? error : .secondary)
                        .padding(.leading, 22)
                }
            }
            if open {
                if !record.diff.isEmpty { DiffView(lines: record.diff, path: record.detail) }
                else if let output = record.output, !output.isEmpty {
                    Text(FindHighlight.apply(AttributedString(output), query: find).text).font(.system(size: type.code, design: .monospaced)).textSelection(.enabled)
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                } else if record.finished {
                    Text("No output").font(.system(size: 11)).foregroundStyle(.tertiary).padding(.leading, 22)
                }
            }
        }
        .animation(Motion.fade(reduceMotion), value: open)
        .animation(Motion.fade(reduceMotion), value: hovering)
        .onChange(of: reveal, initial: true) { _, on in if on { open = true } }
        .onChange(of: forcedOpen, initial: true) { old, new in if new != nil || old != nil { open = new ?? false } }
    }

    @ViewBuilder private var metaView: some View {
        let meta = Self.meta(record)
        let size = AgentTypography.current.body - 2
        if record.kind == .edit {
            let c = Diff.counts(record.diff)
            HStack(spacing: 4) {
                Text("+\(c.added)").foregroundStyle(Color(hex: BotState.finished.hex))
                Text("−\(c.removed)").foregroundStyle(Color(hex: BotState.error.hex))
            }
            .font(.system(size: size, design: .monospaced))
        } else if record.isError {
            // Plain, in the row's red: the whole row already says it failed.
            Text(meta).font(.system(size: size, weight: .semibold)).foregroundStyle(StatusPill.shade(BotState.error.hex))
        } else if !meta.isEmpty {
            Text(meta).font(.system(size: size).monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

/// Lines of a change: added green, removed red, hunks grey. Monospaced.
struct DiffView: View {
    let lines: [DiffLine]
    /// The file, for the colours of its language; none draws it plain.
    var path: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(spacing: 8) {
                    Text(sign(line.mark)).frame(width: 10)
                    Text(SyntaxText.attributed(line.text, path: path, dimmed: line.mark == .removed)).textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .font(.system(size: AgentTypography.current.code, design: .monospaced))
                .padding(.horizontal, 8).padding(.vertical, 1)
                .background(tint(line.mark))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
    }
    private func sign(_ m: DiffLine.Mark) -> String {
        switch m { case .added: "+"; case .removed: "−"; case .hunk: "@"; case .same: " " }
    }
    private func tint(_ m: DiffLine.Mark) -> Color {
        switch m {
        case .added:   Color(hex: BotState.finished.hex).opacity(0.14)
        case .removed: Color(hex: BotState.error.hex).opacity(0.14)
        case .hunk:    Color.secondary.opacity(0.10)
        case .same:    .clear
        }
    }
}

/// Which file the inspector shows; the thread's changed-files card sets it.
@MainActor @Observable
final class InspectorSelection {
    var path: String?
    /// The doc the inspector's Docs reads (`SessionDoc.id`); the thread's plan card sets it.
    var doc: String?
}

/// A request to show one prompt in the thread (Sent messages' Jump): a new one each time, so the same prompt twice still scrolls.
struct ThreadReveal: Equatable {
    let prompt: UUID
    var nonce = UUID()
}

/// A session's thread, turn by turn: the prompt, a folded "Worked N s"
/// header with the tool rows, the answer in markdown, the files it changed.
struct AgentThreadView: View {
    @Environment(ReadAloud.self) private var readAloud
    var hookServer: HookServer = .shared
    @Environment(AgentSessionStore.self) private var sessionStore
    let session: AgentSession
    /// Where to land on open: "end", or a prompt's id for the first unseen turn.
    var jumpTo: String = "end"
    /// Sent messages' Jump (Labs: Session tools): this prompt brought into view, on open or at once.
    var reveal: ThreadReveal? = nil
    /// The first turn that ended while the session wasn't shown: the away summary sits above it.
    var awayFrom: UUID? = nil
    /// The session tools (Labs): find and the rest. Off, the thread draws as it always has.
    var sessionTools = false
    /// Fork, edit and rewind from a turn (Labs: Session tools); nil hides them.
    var turnActions: TurnActions? = nil
    /// How much shows (Labs: Session tools): Summary, Normal or Detailed, kept per session by the window.
    var detail: Binding<ThreadDetail.Level> = .constant(.normal)
    @State private var editingPrompt: UUID?
    /// The picture open in Luna's viewer (Labs: Session tools).
    @State private var viewing: URL?
    @State private var rewindingPrompt: UUID?
    /// Find in the thread (⌘F): its words, where it looks, the match stepped to.
    @State private var finding = false
    @State private var findQuery = ""
    @State private var findScope: ThreadFind.Scope = .messages
    @State private var findCurrent: Int?
    /// The prompt rail: the prompts on screen, the one in view, the last message seen before scrolling up.
    @State private var visiblePrompts: Set<UUID> = []
    @State private var railCurrent: UUID?
    @State private var seenUpTo: UUID?
    /// The thread itself has the keys (⌥↑ ⌥↓), not the composer.
    @FocusState private var threadFocused: Bool

    /// Whether a click in the thread focuses it: with Session tools, unless the click put the cursor in a field (the
    /// question card's Something else), which keeps it.
    nonisolated static func focusesThread(sessionTools: Bool, typing: Bool) -> Bool { sessionTools && !typing }
    /// Where words were picked in a reply: the selection bar sits there. The thread's frame in the window.
    @State private var barAt: CGPoint?
    @State private var threadFrame: CGRect = .zero
    @State private var selectionWatch = SelectionWatch()
    @Environment(InspectorSelection.self) private var inspectorSelection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The thread is at its end: a reply streaming in is followed. Scrolled
    /// up to read, it stays where the user put it.
    @State private var pinned = true
    /// The open question's card is on screen; out of view, its pill shows (Labs: Session tools).
    @State private var questionInView = true
    @State private var questionFlash = false
    private var type: AgentTypography { .current }

    /// Where the scroll stands: how far down, how tall the view, how tall the thread.
    struct ScrollPlace: Equatable, Sendable {
        var offset: CGFloat
        var visible: CGFloat
        var content: CGFloat
        var fromBottom: CGFloat { content - (offset + visible) }
    }

    /// Within this of the end counts as at the end.
    nonisolated static let pinSlack: CGFloat = 40

    /// Whether the thread still follows its end after the scroll moved from
    /// `old` to `new`. The thread growing under a still view keeps what it
    /// was; the view moving (the user's scroll, or ours) decides anew.
    nonisolated static func pinned(was: Bool, from old: ScrollPlace, to new: ScrollPlace) -> Bool {
        guard old.offset != new.offset || old.visible != new.visible else { return was }
        return new.fromBottom <= pinSlack
    }

    /// What find lights in this pass: the words, the current match, what it opens.
    struct Lit: Equatable {
        var query: String?
        var current: ThreadFind.Match?
        var openTurn: UUID?
        var tool: String?
        /// The reply ⌘⇧C copies, worked out once a pass: its footer says so.
        var lastReply: UUID? = nil
        /// The prompts whose turns find matched: their dashes on the rail light.
        var hits: Set<UUID> = []
        /// Each prompt's #M, worked out once a pass.
        var numbers: [UUID: Int] = [:]

        func current(in message: UUID) -> Int? {
            current?.message == message && current?.field == .text ? current?.ordinal : nil
        }
    }

    /// A prompt came into view or left it: the rail's current one is the first on screen.
    private func promptShown(_ id: UUID, _ visible: Bool) {
        if visible { visiblePrompts.insert(id) } else { visiblePrompts.remove(id) }
        if let first = PromptRail.dashes(session.messages).first(where: { visiblePrompts.contains($0.id) }) { railCurrent = first.id }
    }

    /// The rail or ⌥↑ ⌥↓ took you to a prompt.
    private func go(to prompt: UUID, _ scroller: ScrollViewProxy) {
        railCurrent = prompt
        withAnimation(Motion.select(reduceMotion)) { scroller.scrollTo(prompt.uuidString, anchor: .top) }
    }

    /// Where the thread scrolls to show a match: folded work by its turn, the rest by message.
    nonisolated static func anchor(_ match: ThreadFind.Match, in messages: [AgentMessage]) -> String {
        if let turn = ThreadFind.turnToOpen(match, in: messages) { return "work-" + turn.uuidString }
        return match.message.uuidString
    }

    var body: some View {
        let matches = finding ? ThreadFind.matches(findQuery, in: session.messages, scope: findScope) : []
        let current = findCurrent.flatMap { $0 < matches.count ? matches[$0] : nil }
        let lit = Lit(query: finding && !findQuery.isEmpty ? findQuery : nil, current: current,
                      openTurn: current.flatMap { ThreadFind.turnToOpen($0, in: session.messages) },
                      tool: current?.field == .toolOutput ? session.messages.first { $0.id == current?.message }?.tool?.id : nil,
                      lastReply: sessionTools ? ReplyText.lastReply(session.messages, busy: session.isBusy)?.id : nil,
                      hits: PromptRail.prompts(with: matches, in: session.messages),
                      numbers: sessionTools ? MessageNumbers.numbers(session.messages) : [:])
        VStack(spacing: 0) {
            if finding {
                ThreadFindBar(query: $findQuery, scope: $findScope, current: findCurrent, count: matches.count,
                              onStep: { findCurrent = ThreadFind.step(findCurrent, count: matches.count, forward: $0) },
                              onDone: { finding = false; findQuery = ""; findCurrent = nil })
            }
            thread(lit)
        }
        .background {
            if sessionTools {
                ZStack {
                    Button("Find in this session") { finding = true }
                        .keyboardShortcut("f", modifiers: .command)
                    Button("Copy the last reply") {
                        if let reply = ReplyText.lastReply(session.messages, busy: session.isBusy) { Pasteboard.copy(ReplyText.markdown(reply)) }
                    }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    Button("Read the last reply aloud") {
                        if let reply = ReplyText.lastReply(session.messages, busy: session.isBusy) { readAloud.read(reply.text, id: reply.id) }
                    }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    Button("Copy the last code block") {
                        if let code = ReplyText.lastCodeBlock(session.messages, busy: session.isBusy) { Pasteboard.copy(code) }
                    }
                    .keyboardShortcut(";", modifiers: [.command, .shift])
                }
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
            }
        }
        // New words or another place to look: back to the first match.
        .onChange(of: findQuery) { _, _ in findCurrent = matches.isEmpty ? nil : 0 }
        .onChange(of: findScope) { _, _ in findCurrent = matches.isEmpty ? nil : 0 }
        // Luna's own viewer: ‹ › through every picture of the session, yours and the ones the agent read.
        .sheet(isPresented: Binding(get: { viewing != nil }, set: { if !$0 { viewing = nil } })) {
            let pictures = SessionPictures.all(session.messages)
            ImageViewer(pictures: pictures, index: viewing.flatMap { SessionPictures.index(of: $0, in: pictures) } ?? 0,
                        onClose: { viewing = nil })
        }
    }

    private func thread(_ lit: Lit) -> some View {
        // Clipped to its frame: unclipped, it drew up over the window band.
        ScrollViewReader { scroller in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    let turns = Turn.split(session.messages)
                    ForEach(Array(turns.enumerated()), id: \.element.id) { i, turn in
                        turnView(turn, isLast: i == turns.count - 1, lit: lit)
                    }
                    let held = hookServer.held
                    switch AgentCards.pending(for: session, approvals: held.approvals, questions: held.questions) {
                    case .claudeApproval(let a) where a.plan != nil:
                        // A plan: read and commented on in Docs; approved here or there, the same call.
                        let doc = SessionDocs.collect(session.messages, root: session.cwd, pendingPlan: a.plan).first(where: \.waiting)
                        PlanCard(plan: a.plan ?? "", doc: doc, comments: PlanCard.comments(on: doc, session: session.id)) {
                            inspectorSelection.doc = doc?.id
                        } onApprove: {
                            hookServer.decide(.allow, for: a.id)
                        }
                    case .claudeApproval(let a):
                        // The notch's held request: the same call its card makes.
                        ApprovalCard(kind: a.tool == "Bash" ? .command : .fileChange, detail: a.command, reason: nil,
                                     preview: sessionTools ? a.preview : nil) { d in
                            hookServer.decide(d, for: a.id)
                        }
                    case .claudeQuestion(let q):
                        QuestionCard(question: q, onAnswer: { hookServer.answerQuestion($0, for: q.id) }, dictation: sessionTools,
                                     pickTools: sessionTools, later: held.later.contains(q.id),
                                     onLater: sessionTools ? { hookServer.markForLater(q.id) } : nil)
                            .overlay {
                                // Brought into view by the pill: a flash says which.
                                RoundedRectangle(cornerRadius: 10).stroke(Color(hex: BotState.question.hex), lineWidth: 2)
                                    .opacity(questionFlash ? 1 : 0)
                            }
                            .id("question-card")
                            .onScrollVisibilityChange(threshold: 0.2) { visible in if sessionTools { questionInView = visible } }
                            .onDisappear { questionInView = true }
                    case .none:
                        EmptyView()
                    }
                    if let form = session.pendingForm {
                        McpFormCard(form: form) { answer in Task { await sessionStore.answer(form: answer, for: session.id) } }
                            .id(form.id)
                    }
                    if sessionTools { SessionAskCards(session: session) }
                    if sessionTools { CoordinatorCards(session: session) }
                    if sessionTools { ProposalCards(session: session) }
                    if sessionTools { LivePageCards(session: session) }
                    if case .failed(let why) = session.status {
                        if sessionTools {
                            FailureCard(session: session, why: why)
                        } else {
                            Label(why, systemImage: "exclamationmark.triangle").font(.system(size: 12))
                                .foregroundStyle(Color(hex: BotState.error.hex))
                        }
                    } else if session.status == .ended {
                        Label("\(session.kind.displayName) ended", systemImage: "stop.circle").font(.system(size: 12)).foregroundStyle(.secondary)
                    } else if session.status == .working, !session.streaming {
                        // The wait for the first token, counted once a second while it lasts.
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            HStack(spacing: 8) {
                                WindowTypingDots(color: Color(hex: BotState.working.hex))
                                Text(StatusLine.text(for: session, now: context.date) ?? "")
                                    .font(.system(size: type.body - 1)).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                    } else if let line = StatusLine.text(for: session) {
                        Text(line).font(.system(size: type.body - 1)).foregroundStyle(.secondary)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 28).padding(.vertical, 20)
                // A new turn, tool row or card settles in; the stream's text is not animatable and just appears.
                .animation(Motion.follow(reduceMotion), value: session.messages.count)
                .animation(Motion.pop(reduceMotion), value: session.status)
            }
            .onScrollGeometryChange(for: ScrollPlace.self) { g in
                ScrollPlace(offset: g.contentOffset.y, visible: g.containerSize.height, content: g.contentSize.height)
            } action: { old, new in
                let was = pinned
                pinned = Self.pinned(was: pinned, from: old, to: new)
                // Scrolled up to read: what arrives from now on is new below.
                if sessionTools, was != pinned { seenUpTo = pinned ? nil : session.messages.last?.id }
                if old.offset != new.offset, barAt != nil { barAt = nil }
            }
            .overlay(alignment: .trailing) {
                if sessionTools {
                    PromptRailView(dashes: PromptRail.dashes(session.messages, hits: lit.hits), current: railCurrent,
                                   preview: { dash in session.messages.first { $0.id == dash.id }.map { PromptRail.preview($0, number: dash.number) } },
                                   onPick: { go(to: $0, scroller) })
                        .padding(.vertical, 18).padding(.trailing, 8)
                }
            }
            .overlay(alignment: .bottom) {
                let below = sessionTools && !pinned ? PromptRail.newBelow(session.messages, after: seenUpTo) : 0
                let held = hookServer.held
                let asking: Bool = if case .claudeQuestion = AgentCards.pending(for: session, approvals: held.approvals, questions: held.questions) { true } else { false }
                // The card ends the thread, so an open question out of view is below.
                let pill = sessionTools && asking && !questionInView ? QuestionPick.pill(open: 1, above: false) : nil
                ZStack {
                    if let pill {
                        OpenQuestionPill(text: pill) {
                            withAnimation(Motion.select(reduceMotion)) { scroller.scrollTo("question-card", anchor: .center) }
                            withAnimation(Motion.pop(reduceMotion)) { questionFlash = true }
                            withAnimation(Motion.fade(reduceMotion).delay(0.6)) { questionFlash = false }
                        }
                        .transition(.opacity)
                    } else if below > 0 {
                        NewBelowPill(count: below) {
                            pinned = true
                            seenUpTo = nil
                            scroller.scrollTo("end", anchor: .bottom)
                        }
                        .transition(.opacity)
                    }
                }
                .padding(.bottom, 14)
                .animation(Motion.pop(reduceMotion), value: below > 0)
                .animation(Motion.pop(reduceMotion), value: pill)
            }
            .focusable(sessionTools).focusEffectDisabled().focused($threadFocused)
            .simultaneousGesture(TapGesture().onEnded { if Self.focusesThread(sessionTools: sessionTools, typing: BoardView.isTyping()) { threadFocused = true } })
            // After the tap that focuses the thread: a click on the bar must leave the selection where it is.
            .overlay(alignment: .topLeading) {
                if let at = barAt, let actions = turnActions {
                    SelectionBar(onCopy: {
                        NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
                        barAt = nil
                    }, onAdd: {
                        if let words = SelectionWatch.selectedText() { actions.quote(words, nil) }
                        barAt = nil
                    }, onReply: {
                        if let words = SelectionWatch.selectedText() { actions.quote(words, QuoteDraft.number(of: words, in: session.messages)) }
                        barAt = nil
                    })
                    .offset(x: max(8, at.x - 130), y: max(8, at.y - 48))
                }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { threadFrame = $0 }
            .onAppear {
                guard turnActions != nil else { return }
                selectionWatch.start { point in
                    if let point, threadFrame.contains(point) {
                        barAt = CGPoint(x: point.x - threadFrame.minX, y: point.y - threadFrame.minY)
                    } else if barAt != nil {
                        // After the click has landed, so a button on the bar still gets it.
                        DispatchQueue.main.async { barAt = nil }
                    }
                }
            }
            .onDisappear { selectionWatch.stop() }
            .overlay(alignment: .topTrailing) {
                if sessionTools {
                    ThemedSegments(segments: ThreadDetail.Level.allCases.map { ThemedSegment(id: $0, label: $0.label) },
                                   selection: detail, labelPadding: 8, labelSize: 11)
                        .fixedSize()
                        .help("How much of the thread shows: ⌃⌘1 Summary, ⌃⌘2 Normal, ⌃⌘3 Detailed")
                        .padding(.top, 10).padding(.trailing, 30)
                }
            }
            // ⌃⌘1–⌃⌘3 while the thread has the keys: how much shows (⌘1–⌘6 are the window's modes).
            .onKeyPress(characters: .decimalDigits, phases: .down) { press in
                guard sessionTools, let level = ThreadDetail.level(forKey: press.characters, controlCommand: press.modifiers == [.control, .command]) else { return .ignored }
                detail.wrappedValue = level
                return .handled
            }
            // ⌥↑ ⌥↓: the prompt before or after the one in view.
            .onKeyPress(keys: [.upArrow, .downArrow], phases: .down) { press in
                guard sessionTools, press.modifiers == .option else { return .ignored }
                let prompts = PromptRail.dashes(session.messages).map(\.id)
                guard let next = PromptRail.step(from: pinned ? nil : railCurrent, prompts: prompts, up: press.key == .upArrow) else { return .handled }
                go(to: next, scroller)
                return .handled
            }
            // The user's own message brings the end back into view.
            .onChange(of: session.messages.count) { _, _ in
                if session.messages.last?.role == .user, session.messages.last?.waiting == nil { pinned = true }
                if pinned { scroller.scrollTo("end", anchor: .bottom) }
            }
            // Followed only while at the end, and without a curve per piece: a beat's text just lands.
            .onChange(of: session.messages.last?.text) { _, _ in if pinned { scroller.scrollTo("end", anchor: .bottom) } }
            .onAppear {
                // Laid out a beat later: scrolling at once lands short of the end.
                let target = reveal.flatMap { r in session.messages.contains { $0.id == r.prompt } ? r.prompt.uuidString : nil } ?? jumpTo
                DispatchQueue.main.async { scroller.scrollTo(target, anchor: target == "end" ? .bottom : .top) }
            }
            .onChange(of: reveal) { _, r in
                guard let r, session.messages.contains(where: { $0.id == r.prompt }) else { return }
                pinned = false
                go(to: r.prompt, scroller)
            }
            // The match stepped to comes into view; folded work opens around it first.
            .onChange(of: lit.current) { _, match in
                guard let match else { return }
                let anchor = Self.anchor(match, in: session.messages)
                DispatchQueue.main.async {
                    withAnimation(Motion.select(reduceMotion)) { scroller.scrollTo(anchor, anchor: .center) }
                }
            }
        }
        .clipped()
    }

    /// Steer now is offered for a message queued for the next turn while the
    /// agent is busy with this one.
    nonisolated static func canSteerNow(waiting: AgentMessage.Waiting?, status: AgentStatus) -> Bool {
        waiting == .queued && [.working, .approval, .question].contains(status)
    }

    /// Send now is offered for a message the line holds after a stop or a
    /// failure, once the agent rests.
    nonisolated static func canSendNow(waiting: AgentMessage.Waiting?, status: AgentStatus, held: Bool) -> Bool {
        guard waiting == .queued, held else { return false }
        if case .failed = status { return true }
        return status == .idle
    }

    /// What a message of the user's not yet taken is waiting for.
    /// What waits on you now, for the away summary.
    nonisolated static func waitingWords(_ s: AgentSession) -> String? {
        switch s.status {
        case .approval: s.pendingApproval?.kind == .plan ? "A plan waits for your review" : "An approval waits on you"
        case .question: "A question waits on you"
        case .failed(let why): "It stopped: \(why)"
        default: nil
        }
    }

    nonisolated static func waitingLine(_ waiting: AgentMessage.Waiting) -> (symbol: String, text: String) {
        switch waiting {
        case .steering: ("arrow.turn.down.right", "Joining this turn")
        case .queued:   ("clock", "Next turn")
        }
    }

    @ViewBuilder private func turnView(_ turn: Turn, isLast: Bool, lit: Lit) -> some View {
        if sessionTools, !turn.leading.isEmpty { MarkerRow(markers: turn.leading) }
        if let prompt = turn.prompt {
            if prompt.id == awayFrom, let away = AwaySummary.make(session.messages, from: prompt.id, waiting: Self.waitingWords(session)) {
                AwaySummaryCard(summary: away)
            }
            Group {
                if let actions = turnActions, editingPrompt == prompt.id {
                    PromptEditor(session: session, prompt: prompt, actions: actions,
                                 editing: Binding(get: { editingPrompt == prompt.id }, set: { editingPrompt = $0 ? prompt.id : nil }))
                } else {
                    HStack(alignment: .top, spacing: 4) {
                        if let actions = turnActions, prompt.waiting == nil {
                            TurnMenu(session: session, prompt: prompt, actions: actions,
                                     editing: Binding(get: { editingPrompt == prompt.id }, set: { editingPrompt = $0 ? prompt.id : nil }),
                                     rewinding: Binding(get: { rewindingPrompt == prompt.id }, set: { rewindingPrompt = $0 ? prompt.id : nil }))
                                .padding(.top, 6)
                        }
                        VStack(alignment: .trailing, spacing: 6) {
                            if !prompt.images.isEmpty { ImageThumbnails(images: prompt.images, onOpen: sessionTools ? { viewing = $0 } : nil) }
                            if sessionTools, session.leads, case let reports = ThreadReports.parse(prompt.text), !reports.isEmpty {
                                // A thread's report, as its card (Labs: Session tools).
                                ForEach(Array(reports.enumerated()), id: \.offset) { _, report in
                                    ThreadReportCard(report: report, thread: ThreadReports.threads(of: session.id, in: sessionStore.sessions)
                                        .first { $0.title == report.name }?.id)
                                }
                            } else {
                                PromptBubble(text: prompt.text, mentions: prompt.mentions, find: lit.query, findCurrent: lit.current(in: prompt.id),
                                             folds: sessionTools)
                            }
                            // Its time and number under it: what the rail, Sent messages and `#M` name.
                            if sessionTools, let n = lit.numbers[prompt.id] {
                                HStack(spacing: 10) {
                                    if let time = ReplyText.time(prompt.sentAt) { Text(time).monospacedDigit() }
                                    Text(MessageNumbers.label(n)).font(.system(size: 11, design: .monospaced))
                                }
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .id(prompt.id.uuidString)
            .onScrollVisibilityChange(threshold: 0.3) { visible in if sessionTools { promptShown(prompt.id, visible) } }
            .sheet(isPresented: Binding(get: { rewindingPrompt == prompt.id }, set: { rewindingPrompt = $0 ? prompt.id : nil })) {
                if let actions = turnActions {
                    RewindSheet(session: session, prompt: prompt, actions: actions,
                                shown: Binding(get: { rewindingPrompt == prompt.id }, set: { rewindingPrompt = $0 ? prompt.id : nil }))
                }
            }
            // What it named with `@`, as cards: the ticket, pull request, issue or thread as Luna holds it now.
            if !prompt.mentions.isEmpty {
                MentionCards(mentions: prompt.mentions)
                    .frame(maxWidth: 490, alignment: .trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            if let waiting = prompt.waiting {
                let line = Self.waitingLine(waiting)
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Label(line.text, systemImage: line.symbol).font(.system(size: type.small)).foregroundStyle(.secondary)
                    // Held after a stop or a failure: it goes when the user says.
                    if Self.canSendNow(waiting: waiting, status: session.status, held: session.queueHeld) {
                        Button("Send now", systemImage: "arrow.up.circle") {
                            sessionStore.resumeQueue(session.id)
                        }
                        .buttonStyle(.borderless).font(.system(size: type.small))
                        .help("The line waits after Stop or a failure: send what is queued, oldest first")
                    }
                    // A message queued behind the turn can join it instead.
                    if Self.canSteerNow(waiting: waiting, status: session.status) {
                        Button("Steer now", systemImage: "arrow.turn.down.right") {
                            Task { await sessionStore.steerNow(prompt.id, in: session.id) }
                        }
                        .buttonStyle(.borderless).font(.system(size: type.small))
                        .help("Send it into the turn under way instead of waiting for the next (⌘↩ does this as you send)")
                    }
                }
            }
        }
        // The agent's thinking, before its work and reply (Labs: Session tools); Summary leaves it out.
        if sessionTools, ThreadDetail.keeps(.thought, isFinal: false, level) {
            ForEach(turn.thoughts) { thought in
                ThoughtRow(thought: thought, seconds: ThoughtRow.seconds(of: thought, in: session.messages),
                           forcedOpen: ThreadDetail.thoughtsOpen(level),
                           find: lit.query, findCurrent: lit.current(in: thought.id))
                    .id(thought.id.uuidString)
            }
        }
        let running = isLast && session.status == .working
        let line = TurnLine.parts(tools: turn.tools, summary: isLast && !running ? session.lastTurn : nil)
        if !line.isEmpty {
            TurnGroup(parts: line, open: ThreadDetail.workOpen(level, running: running), reveal: lit.openTurn == turn.id) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(turn.notes) { note in
                        MarkdownView(text: note.text, baseSize: type.small, tint: .secondary, lineSpacing: type.lineSpacing,
                                     codeFill: Color.primary.opacity(0.07), find: lit.query, findCurrent: lit.current(in: note.id))
                    }
                    // The turn's rows hang from a rail, so they read as one turn.
                    ToolRail(tools: turn.tools, find: lit.query, reveal: lit.tool, open: ThreadDetail.toolsOpen(level),
                             onPicture: sessionTools ? { viewing = $0 } : nil)
                }
            }
            .id("work-" + turn.id.uuidString)
        }
        if let answer = turn.answer {
            MarkdownView(text: answer.text, baseSize: type.body, tint: .primary, lineSpacing: type.lineSpacing,
                         codeFill: Color.primary.opacity(0.07), streaming: isLast && session.streaming,
                         find: lit.query, findCurrent: lit.current(in: answer.id), codeTools: sessionTools,
                         linksIn: sessionTools ? session.cwd : nil, runIn: sessionTools ? session.cwd : nil)
                .textSelection(.enabled)
                .id(answer.id.uuidString)
            // A finished reply: its time, Copy reply and ⋯.
            if sessionTools, !(isLast && session.isBusy) {
                let aloud = readAloud
                ReplyFooter(reply: answer, isLast: lit.lastReply == answer.id, extra: [
                    aloud.reading == answer.id
                        ? .init(id: "Stop reading", symbol: "speaker.slash") { aloud.stop() }
                        : .init(id: "Read aloud", symbol: "speaker.wave.2") { aloud.read(answer.text, id: answer.id) }])
                if aloud.reading == answer.id { ReadingBar(progress: aloud.progress) { aloud.stop() } }
            }
        }
        let files = ChangedFiles.collect(turn.tools)
        if !files.isEmpty { changedLine(files) }
        // Where the session changed course in or after this turn.
        if sessionTools, !turn.markers.isEmpty { MarkerRow(markers: turn.markers) }
    }

    /// The level the thread is drawn at: Normal unless the session tools are on.
    private var level: ThreadDetail.Level { sessionTools ? detail.wrappedValue : .normal }

    /// One line for what the turn changed; the whole card is the button that
    /// opens the inspector's Changes on it.
    private func changedLine(_ files: [ChangedFiles.File]) -> some View {
        ChangedFilesLine(files: files) { inspectorSelection.path = files.first?.path }
    }
}

/// A turn's tool rows on their rail: a hairline 5 in, the rows 14 past it.
struct ToolRail: View {
    let tools: [ToolRecord]
    var find: String? = nil
    /// The tool whose output find stepped onto.
    var reveal: String? = nil
    var open: Bool? = nil
    var onPicture: ((URL) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(tools) { ToolRow(record: $0, find: find, reveal: reveal == $0.id, forcedOpen: open, onPicture: onPicture) }
        }
        .padding(.leading, 14)
        .overlay(alignment: .leading) { Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1) }
        .padding(.leading, 5)
    }
}

/// "3 files changed +45 −12 ▮▮▮▮▯ Review": a raised card, the doc glyph in
/// the accent, Review as plain accent text. A click anywhere reviews.
struct ChangedFilesLine: View {
    let files: [ChangedFiles.File]
    let onReview: () -> Void

    var body: some View {
        let line = ChangedFiles.line(files)
        let blocks = ChangedFiles.blocks(added: line.added, removed: line.removed)
        Button(action: onReview) {
            HStack(spacing: 10) {
                Image(systemName: "doc").font(.system(size: 13)).foregroundStyle(SettingsTheme.accent)
                Text(line.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
                HStack(spacing: 4) {
                    Text("+\(line.added)").foregroundStyle(Color(hex: BotState.finished.hex))
                    Text("−\(line.removed)").foregroundStyle(Color(hex: BotState.error.hex))
                }
                .font(.system(size: 11.5, design: .monospaced))
                HStack(spacing: 2) {
                    ForEach(0..<5, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 1)
                            .fill(i < blocks.added ? Color(hex: BotState.finished.hex)
                                  : i < blocks.added + blocks.removed ? Color(hex: BotState.error.hex) : Color.primary.opacity(0.1))
                            .frame(width: 6, height: 6)
                    }
                }
                .padding(.leading, 2)
                .accessibilityHidden(true)
                Spacer(minLength: 8)
                Text("Review").font(.system(size: 12)).foregroundStyle(SettingsTheme.accent)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(WindowChrome.raised, in: .rect(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(files.map(\.path).joined(separator: "\n"))
        .accessibilityLabel("\(line.title), \(line.added) added, \(line.removed) removed. Review")
    }
}

/// The user's message: the accent's wash, rounded but for the corner by the edge it leans on.
/// The thread's waiting dots: the study's still (three 5 pt dots at 1, .6
/// and .3) for snapshots and Reduce Motion; in a window, the island's dots
/// that Core Animation swells (`LoopLayer`), never a SwiftUI loop.
struct WindowTypingDots: View {
    let color: Color
    @State private var live = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let opacities: [Double] = [1, 0.6, 0.3]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Self.opacities.indices, id: \.self) { i in
                Circle().fill(color).opacity(Self.opacities[i]).frame(width: 5, height: 5)
            }
        }
        .opacity(live && !reduceMotion ? 0 : 1)
        .overlay {
            if !reduceMotion {
                LoopLayer(loop: .dots(NSColor(color)), live: $live)
                    .frame(width: LoopLayerView.dotInset.width * 2 + LoopLayerView.dotSize * 3 + LoopLayerView.dotSpacing * 2,
                           height: LoopLayerView.dotInset.height * 2 + LoopLayerView.dotSize)
                    .opacity(live ? 1 : 0)
            }
        }
        .accessibilityHidden(true)
    }
}

/// The turn header: open while the turn runs, folded once it ends; a click
/// toggles it afterwards. A chevron, then the time and each count with its glyph.
struct TurnGroup<Content: View>: View {
    let parts: [TurnLine.Part]
    let open: Bool
    /// Find stepped into the folded work: it opens.
    var reveal = false
    @ViewBuilder let content: () -> Content
    @State private var toggled: Bool? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isOpen: Bool { toggled ?? open }

    var body: some View {
        let size = AgentTypography.current.body - 1
        VStack(alignment: .leading, spacing: 6) {
            Button { toggled = !isOpen } label: {
                HStack(spacing: 8) {
                    // chevron.right turned a quarter: chevron.down while open.
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).frame(width: 11)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                    ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                        if i > 0 { Text("·").foregroundStyle(.tertiary) }
                        if let symbol = part.symbol {
                            HStack(spacing: 4) {
                                Image(systemName: symbol).font(.system(size: size - 2))
                                Text(part.text)
                            }
                        } else {
                            Text(part.text)
                        }
                    }
                }
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(.secondary)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(parts.map(\.text).joined(separator: ", "))
            if isOpen { content() }
        }
        .animation(Motion.fade(reduceMotion), value: isOpen)
        .onChange(of: open) { _, _ in toggled = nil }
        .onChange(of: reveal, initial: true) { _, on in if on { toggled = true } }
    }
}
