import SwiftUI
import LunaDesign

/// Which of the composer's lists is open over the session.
enum SessionPick: Equatable { case model, effort }

/// The docked composer: "Queue a follow-up · ⌘↩ steers now · drop a file to
/// attach", the model and effort as the window's `ComposerChip` on black,
/// and Stop with esc while the agent works.
///
/// A session Luna runs goes through the window's own paths: ↩ queues for the
/// next turn, ⌘↩ steers into this one (`AgentSessionStore.send`), its chips
/// change the model and effort (`setModel`, `setEffort`), Stop interrupts. A
/// terminal session's message goes through the mod, as the user's prompt once
/// Claude is idle; its chips send Claude Code's own `/model` and `/effort`
/// the same way, as the window's terminal rows do; its mode stays with ⇧⇥ in
/// the terminal.
struct SessionComposerBar: View {
    var state: IslandState
    let session: NotchSession
    /// A Luna run's own value, read here: its beat redraws the composer, not the session view.
    let box: NotchSessionsLive.Run?
    @Binding var picking: SessionPick?
    var hook: HookServer = .shared
    @Environment(IslandDrafts.self) private var drafts
    @Environment(AgentSessionStore.self) private var store

    private var run: AgentSession? { box?.session }
    @FocusState private var focused: Bool
    /// The `@` list's lit row, and the draft it was closed on (esc): it stays closed until the draft changes.
    @State private var highlighted = 0
    @State private var dismissed: String? = nil

    private var key: String { Self.draftKey(session) }
    private var typed: String { drafts.message(to: key) }
    private var binding: Binding<String> { Binding { drafts.message(to: key) } set: { drafts.setMessage($0, to: key) } }
    private var attachment: URL? { state.sessionAttachment }
    private var working: Bool { run?.isBusy ?? session.state.isProcessing }
    private var folder: URL? { run?.cwd ?? session.cwd.map { URL(fileURLWithPath: $0) } }

    /// An open `@` on the draft, unless esc closed it.
    private var mentionQuery: String? { dismissed == typed ? nil : FileMentions.query(in: typed) }
    /// What `@` offers here: tickets, pull requests, Jira issues, threads (no files: the notch walks no folder).
    private var mentionRows: [MentionCandidate] {
        guard let q = mentionQuery else { return [] }
        let found = MentionSources.candidates(query: q, folder: folder, session: run?.id)
        return Array(SessionMentions.rank(found, query: q).prefix(SessionMentionList.limit))
    }

    /// Where the draft is kept: the window's session id, else the agent's.
    nonisolated static func draftKey(_ s: NotchSession) -> String {
        s.lunaId?.uuidString ?? s.agentSessionId ?? s.id
    }

    nonisolated static func placeholder(luna: Bool, working: Bool, attaching: Bool) -> String {
        if attaching { return "What should it do with the file? · ↩ sends" }
        if luna { return working ? "Queue a follow-up · ⌘↩ steers now · drop a file to attach" : "Message this session · drop a file to attach" }
        return working ? "Queue a follow-up · drop a file to attach" : "Message this session · drop a file to attach"
    }

    /// The chips a session shows: a Luna-run Claude or Codex session's are its
    /// model and effort; a terminal Claude session's send `/model` and `/effort`.
    nonisolated static func hasChips(_ s: NotchSession) -> Bool {
        s.isLuna ? s.kind.hasCLI : s.kind == .claudeCode && s.agentSessionId != nil
    }

    /// A terminal session's mod is polling now: what the composer sends reaches it.
    static func listens(_ s: NotchSession, now: Date = Date(), hook: HookServer = .shared) -> Bool {
        guard let sid = s.agentSessionId else { return false }
        return NotchSessions.listens(lastPoll: hook.commands.lastPoll(for: sid), now: now)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let attachment {
                HStack(spacing: 4) {
                    Image(systemName: "paperclip").font(.system(size: 9))
                    Text(attachment.lastPathComponent).font(.system(size: 10, weight: .medium)).lineLimit(1).truncationMode(.middle)
                    Button { state.sessionAttachment = nil } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                        .buttonStyle(.plain).help("Don't send the file")
                }
                .foregroundStyle(Color.white.opacity(0.7))
                .padding(.horizontal, 7).padding(.vertical, 2.5)
                .background(Color.white.opacity(0.08), in: .capsule)
            }
            HStack(spacing: 6) {
                TextField(Self.placeholder(luna: session.isLuna, working: working, attaching: attachment != nil), text: binding)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12)).foregroundStyle(NotchInk.primary)
                    .focused($focused)
                    .onSubmit { if !pickHighlighted() { send(steer: false) } }
                    .onKeyPress(.upArrow) { moveHighlight(-1) }
                    .onKeyPress(.downArrow) { moveHighlight(1) }
                    .onKeyPress(.tab) { pickHighlighted() ? .handled : .ignored }
                    .onKeyPress(.return, phases: .down) { press in
                        guard press.modifiers.contains(.command), session.isLuna else { return .ignored }
                        send(steer: true)
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        // esc closes an open `@` list first; then it stops the turn.
                        if mentionQuery != nil { dismissed = typed; return .handled }
                        guard working else { return .ignored }
                        stop()
                        return .handled
                    }
                if Self.hasChips(session) { chips }
                if working {
                    ComposerChip(open: false, help: "Stop the running turn", chevron: false, action: stop) {
                        Text("Stop")
                        NotchKeycap("esc")
                    }
                }
                Button { send(steer: false) } label: {
                    Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(canSend ? NotchInk.onTheme : Color.white.opacity(0.35))
                        .frame(width: 24, height: 24)
                        .background(canSend ? NotchInk.theme : Color.white.opacity(0.08), in: .circle)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .help(working ? "Queue it for the next turn" : "Send to the session")
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(Color.white.opacity(0.07), in: .rect(cornerRadius: 11, style: .continuous))
        }
        .onNotchBlack()
        .overlay(alignment: .topLeading) {
            let rows = mentionRows
            if !rows.isEmpty {
                SessionMentionList(rows: rows, highlighted: min(highlighted, rows.count - 1), pick: pick)
                    .alignmentGuide(.top) { $0[.bottom] + 4 }
            }
        }
        .onChange(of: typed) { highlighted = 0 }
        .onAppear { if attachment != nil || drafts.message(to: key).isEmpty == false { focused = true } }
    }

    private func moveHighlight(_ by: Int) -> KeyPress.Result {
        let count = mentionRows.count
        guard count > 0 else { return .ignored }
        highlighted = max(0, min(count - 1, highlighted + by))
        return .handled
    }

    /// ↩ or ⇥ while the `@` list shows: its lit row goes into the draft.
    private func pickHighlighted() -> Bool {
        let rows = mentionRows
        guard !rows.isEmpty else { return false }
        pick(rows[min(highlighted, rows.count - 1)])
        return true
    }

    private func pick(_ row: MentionCandidate) {
        drafts.setMessage(FileMentions.replacing(in: typed, with: "@" + row.token), to: key)
        var picked = drafts.mentions(for: key)
        if !picked.contains(where: { $0.token == row.token }) { picked.append(SessionMention(token: row.token, ref: row.ref)) }
        drafts.setMentions(picked, for: key)
        highlighted = 0
    }

    @ViewBuilder private var chips: some View {
        if let run {
            ComposerChip(open: picking == .model, help: "The model for the next turn") { toggle(.model) } label: {
                HarnessLogo(kind: run.kind, size: 13)
                Text(run.chosenModel.map { ModelNames.chip(chosen: $0, effort: nil, kind: run.kind, models: run.models) }
                     ?? session.model ?? "Default")
            }
            if AgentComposer.efforts(run.kind).count > 1 {
                ComposerChip(open: picking == .effort, help: "How long the model thinks") { toggle(.effort) } label: {
                    Image(systemName: "cellularbars", variableValue: AgentComposer.effortFill(run.kind, effort: run.effort))
                    Text(AgentComposer.effortWord(run.kind, effort: run.effort))
                }
            }
        } else {
            ComposerChip(open: picking == .model, help: "Sends /model to the terminal session") { toggle(.model) } label: {
                HarnessLogo(kind: .claudeCode, size: 13)
                Text(session.model ?? "Model")
            }
            ComposerChip(open: picking == .effort, help: "Sends /effort to the terminal session") { toggle(.effort) } label: {
                Image(systemName: "cellularbars", variableValue: 0.5)
                Text("Effort")
            }
        }
    }

    private func toggle(_ p: SessionPick) { picking = picking == p ? nil : p }

    private var canSend: Bool {
        !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || attachment != nil
    }

    private func send(steer: Bool) {
        guard canSend else { return }
        let text = ModCommand.prompt(typed, attaching: attachment)
        let picked = drafts.mentions(for: key)
        let folder = folder
        // What each `@` names goes to the agent after the words, as the window's composer sends it.
        if let run {
            let id = run.id, kind = run.kind
            Task {
                let named = await MentionSources.prepare(text, picked: picked, folder: folder, kind: kind)
                try? await store.send(text, to: id, steer: steer, context: named.context, mentions: named.mentions)
            }
        } else if let sid = session.agentSessionId {
            // A terminal's prompt has no room apart from the words: what the mentions name follows them.
            Task {
                let named = await MentionSources.prepare(text, picked: picked, folder: folder, kind: .claudeCode)
                hook.send(.submit(text + named.context), to: sid)
            }
        } else { return }
        drafts.setMessage("", to: key)
        drafts.setMentions([], for: key)
        state.sessionAttachment = nil
    }

    private func stop() {
        if let run {
            let id = run.id
            Task { await store.interrupt(id) }
        } else if let sid = session.agentSessionId {
            hook.send(.abort, to: sid)
        }
    }
}

/// The chip's list, on the island's black, over the feed: the window's
/// `PopoverList` (the same rows as its composer's), drawn in place rather than
/// in a popover window the island's pointer tracking would close under it.
struct SessionPickList: View {
    var state: IslandState
    let session: NotchSession
    let run: AgentSession?
    let pick: SessionPick
    let done: () -> Void
    var hook: HookServer = .shared
    @Environment(AgentSessionStore.self) private var store
    @Environment(AgentCatalog.self) private var catalog

    var body: some View {
        NotchPopoverSurface {
            if let run { lunaList(run) } else { terminalList }
        }
        .frame(width: 280)
    }

    @ViewBuilder private func lunaList(_ run: AgentSession) -> some View {
        // Starred models lead (Labs: Session tools), as in the window's list.
        let models = ModelFavourites.ordered(run.models.isEmpty ? catalog.models(for: run.kind) : run.models,
                                             kind: run.kind, starred: ModelFavourites.current)
        switch pick {
        case .model:
            PopoverList(title: "Model", titleDetail: run.kind.displayName,
                        rows: models.prefix(6).enumerated().map { PopoverListRow(id: $1.id, title: ModelNames.label($1), detail: $1.description, key: $0 + 1) },
                        chosen: run.chosenModel ?? "default", width: 280) { id in
                let session = run.id
                Task { try? await store.setModel(id, for: session) }
                done()
            }
        case .effort:
            let model = models.first { $0.id == (run.chosenModel ?? "default") }
            PopoverList(title: "Effort", titleDetail: model.map(ModelNames.label) ?? run.kind.displayName,
                        rows: AgentComposer.effortRows(run.kind, levels: Array(AgentComposer.efforts(run.kind, model: model).prefix(6))),
                        chosen: run.effort ?? "default", width: 280) { id in
                let session = run.id
                Task { try? await store.setEffort(id == "default" ? nil : id, for: session) }
                done()
            }
        }
    }

    @ViewBuilder private var terminalList: some View {
        let sid = session.agentSessionId ?? ""
        switch pick {
        case .model:
            PopoverList(title: "Model", titleDetail: "sent as /model",
                        rows: ModelFavourites.ordered(AgentKind.claudeCode.builtInModels.filter { $0.id != "default" }, kind: .claudeCode,
                                                      starred: ModelFavourites.current).enumerated()
                            .map { PopoverListRow(id: $1.id, title: $1.label, key: $0 + 1) },
                        chosen: nil, width: 280) { id in
                hook.send(.submit(AgentComposer.terminalCommand(model: id)), to: sid)
                done()
            }
        case .effort:
            PopoverList(title: "Effort", titleDetail: "sent as /effort",
                        rows: AgentComposer.effortRows(.claudeCode, levels: AgentComposer.efforts(.claudeCode).filter { $0.id != "default" }),
                        chosen: nil, width: 280) { id in
                hook.send(.submit(AgentComposer.terminalCommand(effort: id)), to: sid)
                done()
            }
        }
    }
}
