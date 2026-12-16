import SwiftUI
import LunaDesign
import BuddyEngine

/// Which card the thread ends with, if any: the request `HookServer` holds
/// for the session (one request, two surfaces), Claude's or Codex's alike.
/// Answered only there (`decide`, `answerQuestion`), as the notch's card is.
enum AgentCards: Equatable {
    case none
    case claudeApproval(ApprovalInfo)
    case claudeQuestion(PendingQuestion)

    /// From the notch's head alone (the board's cards).
    nonisolated static func pending(for session: AgentSession, approval: ApprovalInfo?, question: PendingQuestion?) -> AgentCards {
        pending(for: session, approvals: approval.map { [$0] } ?? [], questions: question.map { [$0] } ?? [])
    }

    /// From the whole queue: each session its own oldest request, wherever it waits in the line.
    nonisolated static func pending(for session: AgentSession, approvals: [ApprovalInfo], questions: [PendingQuestion]) -> AgentCards {
        // The held request of any session Luna runs: Claude's session id, Codex's thread id.
        guard let id = session.agentSessionId else { return .none }
        if let approval = approvals.first(where: { $0.sessionId == id }) { return .claudeApproval(approval) }
        // A form held in the notch too is the form card here, not a second question card.
        if session.pendingForm == nil, let question = questions.first(where: { $0.sessionId == id }) { return .claudeQuestion(question) }
        return .none
    }
}

/// The line under the last turn: every wait, named.
enum StatusLine {
    nonisolated static func text(for s: AgentSession, now: Date = Date()) -> String? {
        switch s.status {
        case .approval: return "Waiting for your approval"
        case .question: return "Waiting for your answer"
        case .idle where !s.messages.isEmpty:
            let m = Int(now.timeIntervalSince(s.lastActivity) / 60)
            return "\(s.kind.displayName) went idle" + (m >= 1 ? " · \(m) m ago" : "")
        case .working where !s.streaming:
            // Before the first token: the terminal's spinner, in words, with how long.
            let secs = Int(now.timeIntervalSince(s.lastActivity))
            return "\(s.kind.displayName) is thinking" + (secs >= 1 ? " · \(secs) s" : "")
        case .failed(let why): return why
        default: return nil
        }
    }
}

/// Command or file, reason, three answers. Both agents share the look.
struct ApprovalCard: View {
    let kind: AgentApproval.Kind
    let detail: String
    let reason: String?
    /// The head, when the kind's own words would mislead (the Inbox names a tool that is neither: "Wants to use WebFetch").
    var title: String? = nil
    /// The change itself (Labs: Session tools): the diff in the card, a command whole with its folder.
    var preview: ApprovalPreview? = nil
    let onDecide: (HookServer.Decision) -> Void
    @State private var showAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title ?? (kind == .command ? "Wants to run a command" : "Wants to change files"), systemImage: "hand.raised")
                .font(.system(size: 12, weight: .semibold))
            if let preview { change(preview) } else {
                Text(detail).font(.system(size: AgentTypography.current.code, design: .monospaced)).textSelection(.enabled)
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.background, in: RoundedRectangle(cornerRadius: 6))
            }
            if let reason, !reason.isEmpty { Text(reason).font(.system(size: 11)).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("Deny") { onDecide(.deny) }
                Button("Always allow") { onDecide(.always) }
                Button("Allow") { onDecide(.allow) }
                    .buttonStyle(.borderedProminent).tint(SettingsTheme.accent).keyboardShortcut(.defaultAction)
            }
            .controlSize(.small)
        }
        .padding(12)
        .background(Color(hex: BotState.approval.hex).opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(hex: BotState.approval.hex).opacity(0.35)))
    }

    @ViewBuilder private func change(_ preview: ApprovalPreview) -> some View {
        switch preview.body {
        case .diff(let file, let lines, let more):
            HStack(spacing: 6) {
                Text(file).font(.system(size: 12, weight: .semibold, design: .monospaced))
                Text(preview.counts).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
            }
            DiffView(lines: showAll ? preview.all : lines, path: file)
            if !showAll, let words = ApprovalPreview.moreLine(more) {
                Button(words) { showAll = true }
                    .buttonStyle(.plain).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .help("Show the whole change here")
            }
        case .command(let command, let folder):
            VStack(alignment: .leading, spacing: 4) {
                Text(command).font(.system(size: AgentTypography.current.code, design: .monospaced)).textSelection(.enabled)
                if let folder {
                    Label((folder as NSString).abbreviatingWithTildeInPath, systemImage: "folder")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

/// A plan Claude wrote, waiting on you: the doc as a card. A click opens it
/// beside the thread in Docs, to read and comment on; Approve and build
/// skips the review (the same call as the notch's Allow).
struct PlanCard: View {
    let plan: String
    let doc: SessionDoc?
    let comments: Int
    let onOpen: () -> Void
    let onApprove: () -> Void

    /// Comments on the plan, waiting in the review or sent.
    @MainActor static func comments(on doc: SessionDoc?, session: UUID, tray: ReviewTray = .shared) -> Int {
        guard let doc else { return 0 }
        let key = DocReader.commentPath(doc)
        return ((tray.comments[session] ?? []) + (tray.sent[session] ?? [])).filter { $0.doc != nil && $0.path == key }.count
    }

    /// "~/.claude/plans/hook-timeout.md · 6 steps · 52 lines".
    nonisolated static func line(plan: String, doc: SessionDoc?) -> String {
        let place = doc.flatMap { $0.path.isEmpty ? nil : $0.folder + $0.name } ?? "plan mode"
        let steps = SessionDocs.steps(in: plan)
        return [place, steps > 0 ? "\(steps) step\(steps == 1 ? "" : "s")" : nil, "\(SessionDocs.lineCount(plan)) lines"]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    DocTile(kind: .plan, waiting: true, size: CGSize(width: 34, height: 40))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(SessionDocs.title(of: plan) ?? doc?.name ?? "Plan").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            DocTag(kind: .plan)
                        }
                        Text(Self.line(plan: plan, doc: doc)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if comments > 0 { CommentCount(count: comments) }
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Open the plan beside the thread, to read and comment on it")
            Divider()
            HStack(spacing: 6) {
                Button(action: onOpen) { Label("Open in Docs", systemImage: "sidebar.trailing") }
                    .buttonStyle(.plain).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(SettingsTheme.accent)
                Spacer()
                Button("Approve and build", action: onApprove)
                    .buttonStyle(InspectorButtonStyle(tone: .grey, height: 26))
                    .help("Leaves plan mode and builds it; comments in your review wait in Docs")
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(SettingsTheme.page)
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(SettingsTheme.accent, lineWidth: 1.5))
        .shadow(color: Color(red: 30 / 255, green: 20 / 255, blue: 70 / 255).opacity(0.08), radius: 9, y: 6)
    }
}

/// One question of an AskUserQuestion: numbered options and an Other field.
struct QuestionCard: View {
    var composerVoice: AskVoice = ComposerVoice.shared
    let question: PendingQuestion
    let onAnswer: (String) -> Void
    /// The mic in Something else (Labs: Session tools): held, it types what is said into the field.
    var dictation = false
    /// The agent's pick marked, details and previews, ↩ and For later (Labs: Session tools). Off, the card is as it was.
    var pickTools = false
    /// Put off for later (`HookServer.held.later`): the card folds to a line until Answer now.
    var later = false
    var onLater: (() -> Void)? = nil
    @State private var other = ""
    @State private var listening = false
    @State private var hovered: Int?
    @State private var unfolded = false

    /// Only a field that takes words gets the mic.
    nonisolated static func offersMic(allowsFreeText: Bool, dictation: Bool) -> Bool { allowsFreeText && dictation }

    /// What was said, after what is in the field; it never answers: ↩ or Answer does.
    nonisolated static func dictated(_ field: String, said: String) -> (field: String, answers: Bool) {
        (ComposerVoice.appending(said, to: field), false)
    }

    nonisolated static func placeholder(listening: Bool) -> String { listening ? "Listening…" : "Something else…" }
    /// Ticked options, by step: the next question starts with none.
    @State private var picked: (step: String, picks: Set<String>) = ("", [])

    private var picks: Set<String> { picked.step == question.stepId ? picked.picks : [] }

    var body: some View {
        if pickTools, later, !unfolded { folded } else { card }
    }

    /// For later: one line, the question waiting; Answer now opens it again here.
    private var folded: some View {
        HStack(spacing: 8) {
            Image(systemName: "clock").foregroundStyle(Color(hex: BotState.question.hex))
            Text("For later").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            Text(question.question).font(.system(size: AgentTypography.current.small)).lineLimit(1)
            Spacer(minLength: 6)
            Button("Answer now") { unfolded = true }.controlSize(.small)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color(hex: BotState.question.hex).opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(hex: BotState.question.hex).opacity(0.25)))
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "questionmark.circle")
                Text([question.progress, question.header].compactMap { $0 }.joined(separator: " · "))
                if pickTools, let onLater, !later {
                    Spacer()
                    Button("For later") { onLater() }
                        .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
                        .help("Keep it waiting in Needs you without opening the notch; nothing is answered")
                }
            }
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            Text(question.question).font(.system(size: AgentTypography.current.body, weight: .medium))
            if pickTools {
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) { options }
                    if QuestionPick.hasPreviews(question) { previewPane }
                }
            } else {
                options
            }
            otherRow
            if pickTools, let pick = QuestionPick.pick(question), let answer = QuestionPick.onReturn(question) {
                HStack {
                    pickButton(label: QuestionPick.label(question.options[pick]), answer: answer)
                    Spacer()
                    Text("↩ takes the agent's pick").font(.system(size: 11)).foregroundStyle(.tertiary)
                }
            }
        }
        .padding(12)
        .background(Color(hex: BotState.question.hex).opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(hex: BotState.question.hex).opacity(0.35)))
    }

    /// The pick's button; ↩ only while the field is empty, so a typed answer is never overridden.
    @ViewBuilder private func pickButton(label: String, answer: String) -> some View {
        let button = Button(label) { onAnswer(answer) }
            .buttonStyle(.borderedProminent).tint(SettingsTheme.accent).controlSize(.small)
        if other.isEmpty { button.keyboardShortcut(.defaultAction) } else { button }
    }

    private var previewPane: some View {
        let shown = QuestionPick.previewed(question, hovered: hovered)
        return VStack(alignment: .leading, spacing: 6) {
            if let shown, let text = QuestionPick.preview(question, option: shown) {
                Text("Preview of \(shown + 1)").font(.system(size: 11)).foregroundStyle(.secondary)
                ScrollView([.vertical, .horizontal]) {
                    Text(text).font(.system(size: AgentTypography.current.code - 1, design: .monospaced))
                        .textSelection(.enabled).padding(8).frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .frame(height: 120)
                .background(.background, in: RoundedRectangle(cornerRadius: 8))
            } else {
                Text("No preview for this option").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
        }
        .frame(width: 220, alignment: .leading)
    }

    @ViewBuilder private var options: some View {
        ForEach(Array(question.options.enumerated()), id: \.offset) { i, option in
                Button { choose(option) } label: {
                    HStack {
                        if question.multiSelect {
                            Image(systemName: picks.contains(option) ? "checkmark.square.fill" : "square")
                                .foregroundStyle(picks.contains(option) ? AnyShapeStyle(SettingsTheme.accent) : AnyShapeStyle(.secondary))
                        }
                        if pickTools {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(QuestionPick.label(option)).font(.system(size: AgentTypography.current.small,
                                                                                   weight: QuestionPick.pick(question) == i ? .semibold : .regular))
                                    if QuestionPick.pick(question) == i { RecommendedTag() }
                                }
                                if let detail = QuestionPick.detail(question, option: i) {
                                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            Text(option).font(.system(size: AgentTypography.current.small))
                        }
                        Spacer()
                        Text("\(i + 1)").font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
                    }
                    .padding(8).frame(maxWidth: .infinity)
                    .background(.background, in: RoundedRectangle(cornerRadius: 6))
                    .overlay {
                        if pickTools, QuestionPick.pick(question) == i {
                            RoundedRectangle(cornerRadius: 6).stroke(Color(hex: BotState.question.hex).opacity(0.5))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in if pickTools { hovered = inside ? i : (hovered == i ? nil : hovered) } }
            }
    }

    @ViewBuilder private var otherRow: some View {
            if question.allowsFreeText || question.multiSelect {
                HStack {
                    if question.allowsFreeText {
                        // As big as an option row, growing to five lines: a written answer is often a sentence or two.
                        TextField(dictation ? Self.placeholder(listening: listening) : "Something else…", text: $other, axis: .vertical)
                            .textFieldStyle(.plain).font(.system(size: AgentTypography.current.small))
                            .lineLimit(1...5)
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .background(.background, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.14)))
                            .onSubmit { send() }
                        if Self.offersMic(allowsFreeText: question.allowsFreeText, dictation: dictation) { mic }
                    } else {
                        Text("Pick as many as apply").font(.system(size: 11)).foregroundStyle(.secondary)
                        Spacer()
                    }
                    Button("Answer") { send() }.disabled(reply == nil)
                        .buttonStyle(InspectorButtonStyle(tone: reply == nil ? .grey : .primary, height: 32, size: 12.5))
                }
            }
    }

    /// Held: the composer's microphone (one owner, `ComposerVoice`) listens; let go, the words land in the field.
    private var mic: some View {
        Image(systemName: listening ? "mic.fill" : "mic")
            .font(.system(size: 12))
            .foregroundStyle(listening ? AnyShapeStyle(SettingsTheme.accent) : AnyShapeStyle(.secondary))
            .frame(width: 24, height: 22).contentShape(.rect)
            .onLongPressGesture(minimumDuration: 0, maximumDistance: 60, perform: {}, onPressingChanged: { pressing in
                pressing ? startListening() : stopListening()
            })
            .help("Hold to dictate into this field; ↩ answers")
    }

    private func startListening() {
        let voice = composerVoice
        guard !voice.isListening else { return }
        Task { listening = await voice.begin() }
    }

    private func stopListening() {
        guard listening else { return }
        listening = false
        Task { if let words = await composerVoice.end() { other = Self.dictated(other, said: words).field } }
    }

    /// One option answers; with several to pick, it ticks.
    private func choose(_ option: String) {
        guard question.multiSelect else { onAnswer(option); return }
        var picks = picks
        if picks.remove(option) == nil { picks.insert(option) }
        picked = (question.stepId, picks)
    }

    private var reply: String? {
        if question.multiSelect { return question.answer(picking: picks, other: other) }
        let text = other.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private func send() {
        guard let reply else { return }
        onAnswer(reply)
        other = ""
    }
}

/// The agent's own pick, marked on its option: the question's cyan, never the theme.
struct RecommendedTag: View {
    var body: some View {
        Text("RECOMMENDED").font(.system(size: 9.5, weight: .bold)).tracking(0.4)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .foregroundStyle(StatusPill.shade(BotState.question.hex))
            .background(Color(hex: BotState.question.hex).opacity(0.16), in: RoundedRectangle(cornerRadius: 5))
    }
}
