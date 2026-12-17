import SwiftUI
import LunaDesign
import AppKit
import UniformTypeIdentifiers
import BuddyEngine

/// The message field with its chips. As a hero (no session yet) it also
/// chooses the folder and the agent; in a session those are fixed.
struct AgentComposer: View {
    @Environment(AgentSessionStore.self) private var sessionStore
    @Environment(BoostStore.self) private var boostStore
    @Environment(IslandState.self) private var islandState
    @Environment(RunController.self) private var runController
    @Environment(AgentInstalls.self) private var installs
    @Environment(AgentCatalog.self) private var agentCatalog
    @Environment(AssistantSignIn.self) private var signIn
    var githubMentions: GitHubMentions = .shared
    @Environment(SnippetStore.self) private var snippetStore
    @Environment(BoardStore.self) private var boardStore
    @Environment(SessionGitContext.self) private var gitContext
    var composerVoice: AskVoice = ComposerVoice.shared
    @Binding var draft: String
    @Binding var newKind: AgentKind
    @Binding var newFolder: URL?
    @Binding var attachments: [URL]
    let session: AgentSession?
    /// Every command the palette may list beyond the session's own.
    var catalog: [AgentCommand] = []
    var hero = false
    var terminalName: String? = nil
    /// ↩: sends, or while the agent works queues for the next turn.
    let onSend: () -> Void
    /// ⌘↩ while the agent works: into this turn now.
    var onSteer: () -> Void = {}
    let onStop: () -> Void
    let onModel: (String?) -> Void
    let onMode: (String) -> Void
    var onEffort: (String?) -> Void = { _ in }
    /// The hero's model, effort and mode: the new session's start flags.
    var newModel: Binding<String?> = .constant(nil)
    var newEffort: Binding<String?> = .constant(nil)
    var newMode: Binding<String?> = .constant(nil)
    /// The hero's engine choice (`HarnessChoice`): who pays for the new
    /// session; nil = its CLI's sign-in. Fixed once the session starts.
    var newEngine: Binding<HarnessChoice?> = .constant(nil)
    /// A worktree made from a session's branch menu: a new session works there.
    var onNewSessionIn: (URL) -> Void = { _ in }
    /// The model list's "New Codex session…": the harness is fixed once a
    /// session starts, so another one opens on the other. None hides the link.
    var onNewSessionWith: ((AgentKind) -> Void)? = nil
    var onLinked: (URL) -> Void = { _ in }
    /// The token saver: the hero's for the new session, a session's own.
    var saver: Binding<TokenSaver.State> = .constant(TokenSaver.State())
    /// A terminal row's chips send a slash command through the mod.
    var onTerminalCommand: (String) -> Void = { _ in }
    /// What `@` picked beside the draft: expanded on send while its token is still in the text.
    var mentions: Binding<[SessionMention]> = .constant([])
    /// The hero's Compare with: a second engine the first message also goes to, each in its own worktree.
    var compareWith: Binding<AgentKind?> = .constant(nil)
    @State private var choosingCompare = false
    /// The hero's Coordinator (Labs: Session tools): the new session plans, keeps a Work list and proposes threads.
    var coordinator: Binding<Bool> = .constant(false)
    /// Tickets whose "Binds LUNA-14" was taken off this draft (`StartWork`).
    var unbound: Binding<Set<UUID>> = .constant([])
    /// Labs: Session tools, read once by AgentsView: off, the composer is as it was.
    var sessionTools = false
    /// Sent messages' Jump: a session and one of its prompts, shown in the thread.
    var onJump: (UUID, UUID) -> Void = { _, _ in }
    /// ↑ recall's place in what this session sent.
    @State private var recall = PromptRecall()
    @State private var showingSent = false
    /// Compact and send (Labs: Session tools): `/compact`, then the message; nil never asks.
    var onCompactThenSend: (() -> Void)? = nil
    /// Drafts put aside with ⌘S (Labs: Session tools), the window's, and whose box this is.
    var stash: Binding<DraftStash> = .constant(DraftStash())
    var stashRow: String? = nil
    /// The session's note saved (Labs: Session tools); nil shows no note chip.
    var onNote: ((String) -> Void)? = nil
    /// Send later (Labs: Session tools, pin 43): the draft armed for a time or another session's
    /// turn end (`ArmedSend`); nil hides the menu. The sessions at work it may wait on.
    var onSendLater: ((ArmedSend) -> Void)? = nil
    var finishing: [(UUID, String)] = []
    /// Autopilot for this session (Labs: Session tools, pin 44); nil hides its chip.
    var autopilot: Binding<Autopilot.Settings>? = nil
    var autopilotLog = Autopilot.Log()
    /// Boosts (Labs: Session tools, pin 49): the one picked for the next message; nil hides the chip.
    var boost: Binding<Boost?>? = nil
    /// Second opinion: a fork to the other CLI; nil where there is none.
    var onSecondOpinion: (() -> Void)? = nil
    /// The bigger editor (⌘⇧E) is open.
    @State private var editingBig = false
    /// The box's field: a click anywhere on the card puts the cursor there, not only on its one line.
    @FocusState private var fieldFocused: Bool
    @State private var choosingStash = false
    @State private var choosingLater = false
    @State private var choosingAutopilot = false
    @State private var choosingBoost = false
    /// Starred models (Labs: Session tools), read as the model list opens.
    @State private var favourites: [String] = []
    /// What ↩ held back to ask first: a key in the words, the cache gone cold.
    @State private var notice: ComposerNotice?
    /// Keys let through with Send anyway, per session, by a hash in memory (`SecretLike.Allowed`): never the key.
    @State private var allowedKeys: [String: SecretLike.Allowed] = [:]
    /// Files dragged over the box: how many, nil while nothing is (Labs: Session tools).
    @State private var dropCount: Int?

    @State private var highlighted = 0
    @State private var picking = false
    @State private var choosingEffort = false
    @State private var choosingMode = false
    /// A terminal row's two lists, which send Claude Code's own commands.
    @State private var terminalModel = false
    @State private var terminalEffort = false
    @State private var choosingProject = false
    /// Open project, opening a project for the session (direct build).
    @State private var openingProject = false
    @State private var saving = false
    /// The Add key sheet, from the engine menu's "Add a key…".
    @State private var keySheet: HarnessChoice?
    /// The project's files for `@`, read on the first `@` and kept while the composer is up.
    @State private var files: [String] = []
    @State private var refs: [GitHubRef] = []
    /// The machine's search for what was typed, while it waits or runs.
    @State private var refSearch: Task<Void, Never>?
    @State private var filesFor: URL?
    /// The query the user closed the palette on; it stays closed until the draft changes.
    @State private var dismissed: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// What the model chip says: the pick, or the default plus what actually answered.
    nonisolated static func modelChip(chosen: String?, reported: String?, models: [AgentModel]) -> String {
        if let chosen, chosen != "default" { return models.first { $0.id == chosen }?.label ?? chosen }
        return reported.map { "Default · \($0)" } ?? "Default"
    }

    /// What a mode means, in PandaCode's words (approval-modes.ts). Full
    /// access is there to choose on purpose; a session never starts on it.
    nonisolated static func modes(_ kind: AgentKind) -> [(id: String, label: String, detail: String)] {
        switch kind {
        case .claudeCode:
            [("default", "Standard", "Asks you when approval is needed"),
             ("acceptEdits", "Accept edits", "Edits files on its own; other actions may ask"),
             ("auto", "Auto", "Decides on its own, asks only when unsure"),
             ("plan", "Plan mode", "Explores and plans before changing anything"),
             ("bypassPermissions", "Full access", "Runs tools without asking, outside this project too")]
        case .codex:
            [("workspace-write", "Standard", "Works in this project; asks for more permission"),
             ("auto-review", "Approve for me", "Codex reviews its own requests, in the sandbox"),
             ("read-only", "Read only", "Reads the project; writes nothing"),
             ("full-access", "Full access", "No prompts and no sandbox, network too")]
        case .apple:
            // Apple's runner has no shell: its modes are only about writing files in the project.
            [("default", "Standard", "Asks you before each change to a file"),
             ("acceptEdits", "Accept edits", "Changes files in this project on its own"),
             ("plan", "Read only", "Reads the project; changes nothing")]
        case .opencode:
            [("default", "Standard", "OpenCode's own rules: it asks when they say to")]
        }
    }

    /// Each mode's SF Symbol, as PandaCode draws its rows.
    nonisolated static func modeSymbol(_ mode: String) -> String {
        switch mode {
        case "acceptEdits": "pencil"
        case "auto", "auto-review": "sparkle"
        case "plan": "list.clipboard"
        case "read-only": "eye"
        case "bypassPermissions", "full-access": "lock.open"
        default: "checkmark.shield"
        }
    }

    nonisolated static func modeChip(_ kind: AgentKind, mode: String) -> String {
        modes(kind).first { $0.id == mode }?.label ?? mode
    }

    /// How hard the model thinks. "default" means no flag.
    nonisolated static func efforts(_ kind: AgentKind) -> [(id: String, label: String, detail: String)] {
        switch kind {
        case .claudeCode:
            [("default", "Default effort", "The model's usual depth"),
             ("low", "Low", "Quick answers, little deliberation"),
             ("medium", "Medium", "Balanced"),
             ("high", "High", "Thinks longer before acting"),
             ("xhigh", "Extra high", "Long deliberation for hard problems"),
             ("max", "Max", "Everything it has")]
        case .codex:
            [("default", "Default effort", "The model's usual depth"),
             ("low", "Low", "Quick answers"), ("medium", "Medium", "Balanced"), ("high", "High", "Thinks longer")]
        case .apple:
            [("default", "Default effort", "Apple's model has one depth")]
        case .opencode:
            [("default", "Default effort", "OpenCode's model, as its config says")]
        }
    }

    /// The efforts `model` takes, when its CLI said; every level otherwise.
    nonisolated static func efforts(_ kind: AgentKind, model: AgentModel?) -> [(id: String, label: String, detail: String)] {
        let all = efforts(kind)
        guard let offered = model?.efforts, !offered.isEmpty else { return all }
        return all.filter { $0.id == "default" || offered.contains($0.id) }
    }

    nonisolated static func effortChip(_ kind: AgentKind, effort: String?) -> String {
        efforts(kind).first { $0.id == (effort ?? "default") }?.label ?? effort ?? "Default effort"
    }

    /// The effort chip's word: the level, or "Effort" while it is the model's own.
    nonisolated static func effortWord(_ kind: AgentKind, effort: String?) -> String {
        guard let effort, effort != "default" else { return "Effort" }
        return efforts(kind).first { $0.id == effort }?.label ?? effort.capitalized
    }

    /// How full the chip's bars are: a quarter for Low, all of them for the top level.
    nonisolated static func effortFill(_ kind: AgentKind, effort: String?) -> Double {
        let levels = efforts(kind).map(\.id).filter { $0 != "default" }
        guard let effort, let i = levels.firstIndex(of: effort) else { return 0 }
        return Double(i + 1) / Double(levels.count)
    }

    nonisolated static func isFullAccess(_ mode: String) -> Bool { mode == "bypassPermissions" || mode == "full-access" }

    /// ⇧⇥ in the field, as in Claude Code's terminal: the next of the first
    /// four modes, round the end. Full access is never stepped into; from it
    /// the cycle starts again at the first.
    nonisolated static func nextMode(_ kind: AgentKind, after mode: String) -> String {
        let cycle = modes(kind).map(\.id).filter { !isFullAccess($0) }
        guard let i = cycle.firstIndex(of: mode) else { return cycle.first ?? mode }
        return cycle[(i + 1) % cycle.count]
    }

    /// Only Claude Code cycles its modes with ⇧⇥.
    nonisolated static func cyclesModes(_ kind: AgentKind) -> Bool { kind == .claudeCode }

    /// The effort list's foot: the levels shown are the model's own.
    nonisolated static func effortNote(_ kind: AgentKind, model: String) -> String {
        let own = "Only the levels \(model) takes."
        guard kind == .claudeCode else { return own }
        let codex = efforts(.codex).filter { $0.id != "default" }.map(\.label)
        return own + " Codex lists \(codex.dropLast().joined(separator: ", ")) and \(codex.last ?? "")."
    }

    /// The model list's link to effort names the level, Default while the model's own.
    nonisolated static func effortLinkValue(_ kind: AgentKind, effort: String?) -> String {
        guard let effort, effort != "default" else { return "Default" }
        return effortWord(kind, effort: effort)
    }

    /// The effort list's rows, each with its bars.
    nonisolated static func effortRows(_ kind: AgentKind, levels: [(id: String, label: String, detail: String)]) -> [PopoverListRow] {
        levels.map {
            PopoverListRow(id: $0.id, title: $0.id == "default" ? "Default" : $0.label, detail: $0.detail,
                           bars: effortFill(kind, effort: $0.id))
        }
    }

    /// The mode list's rows. Full access goes last, set apart in the
    /// approval colour: it is there to choose on purpose.
    nonisolated static func modeRows(_ kind: AgentKind) -> [PopoverListRow] {
        let all = modes(kind)
        return all.filter { !isFullAccess($0.id) }.map { PopoverListRow(id: $0.id, title: $0.label, detail: $0.detail, symbol: modeSymbol($0.id)) }
            + all.filter { isFullAccess($0.id) }.map { PopoverListRow(id: $0.id, title: $0.label, detail: $0.detail, symbol: modeSymbol($0.id), caution: true) }
    }

    /// What a terminal row's chip sends: Claude Code's own slash commands.
    nonisolated static func terminalCommand(model: String) -> String { "/model \(model)" }
    nonisolated static func terminalCommand(effort: String) -> String { "/effort \(effort)" }

    /// The agent is busy with a turn: it works, or the turn waits on the
    /// user. Stop is offered (it denies what waits), ↩ queues, ⌘↩ steers, and
    /// the branch menu writes nothing.
    nonisolated static func isBusy(_ status: AgentStatus?) -> Bool {
        status.map { [.working, .approval, .question].contains($0) } ?? false
    }

    /// Esc is the Stop chip's only while the palette is closed: open, esc closes it.
    /// While ↑ recall shows a prompt, esc puts the draft back instead.
    nonisolated static func stopShortcut(paletteOpen: Bool, recalling: Bool = false) -> SwiftUI.KeyboardShortcut? {
        paletteOpen || recalling ? nil : SwiftUI.KeyboardShortcut(.escape, modifiers: [])
    }

    /// The first message starts the session: it needs a folder and a word.
    /// The hero's Coordinator (Labs: Session tools): only where Luna's MCP reaches the agent.
    nonisolated static func offersCoordinator(_ kind: AgentKind) -> Bool { kind == .claudeCode || kind == .codex }

    nonisolated static func heroCanSend(draft: String, folder: URL?) -> Bool {
        folder != nil && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if hero || session != nil { contextRow }
            if sessionTools, let session, let onNote {
                // The note (yours only, never sent) and the way to the bigger editor.
                HStack(spacing: 6) {
                    SessionNoteChip(note: session.note, onSave: onNote)
                    Spacer(minLength: 0)
                    Button { editingBig = true } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 11)).foregroundStyle(.secondary)
                            .frame(width: 22, height: 22).contentShape(.rect)
                    }
                    .buttonStyle(.plain).help("Open the editor (⌘⇧E)")
                }
            }
            if let notice { noticeView(notice) }
            if let caption = recall.caption(sentHistory, draft: draft) {
                HStack(spacing: 6) { ListKeycap("↑"); Text(caption) }
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            TextField(placeholder, text: $draft, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(hero ? 3...10 : 2...8).font(.system(size: AgentTypography.current.body))
                .focused($fieldFocused)
                .onSubmit { if paletteQuery == nil { submit() } else { pickHighlighted() } }
                // ⌥↩ while the cache question shows: compact, then send.
                .onKeyPress(keys: [.return], phases: .down) { press in
                    guard press.modifiers == .option, case .cold = notice, let compact = onCompactThenSend else { return .ignored }
                    notice = nil
                    compact()
                    return .handled
                }
                // The palette's ↑ first; else, in an empty box, what was sent (Labs: Session tools).
                .onKeyPress(keys: [.upArrow], phases: [.down, .repeat]) { press in
                    if paletteQuery != nil { highlighted = max(0, highlighted - 1); return .handled }
                    guard sessionTools, PromptRecall.takes(modifiers: press.modifiers),
                          let text = recall.up(sentHistory, draft: draft) else { return .ignored }
                    draft = text
                    return .handled
                }
                // ⌘V with an image and no text on the pasteboard: the image is attached (Labs: Session tools).
                // ⌘S: the draft put aside and the box cleared; the Stashed chip brings it back.
                .onKeyPress(characters: ["s"], phases: .down) { press in
                    guard sessionTools, press.modifiers == .command else { return .ignored }
                    if stash.wrappedValue.stash(draft, row: stashRow) { draft = ""; mentions.wrappedValue = [] }
                    return .handled
                }
                .onKeyPress(characters: ["v"], phases: .down) { press in
                    guard press.modifiers == .command, sessionTools,
                          NSPasteboard.general.string(forType: .string) == nil,
                          let url = SessionImages.savePasted() else { return .ignored }
                    attachments.append(url)
                    return .handled
                }
                .onKeyPress(keys: [.downArrow], phases: [.down, .repeat]) { press in
                    if paletteQuery != nil { highlighted += 1; return .handled }
                    guard sessionTools, PromptRecall.takes(modifiers: press.modifiers),
                          let text = recall.down(sentHistory, draft: draft) else { return .ignored }
                    draft = text
                    return .handled
                }
                .onKeyPress(keys: [.tab, Self.backTab], phases: .down) { press in
                    if press.modifiers.contains(.shift) || press.key == Self.backTab {
                        guard hero || session != nil, Self.cyclesModes(kind) else { return .ignored }
                        setMode(Self.nextMode(kind, after: mode))
                        return .handled
                    }
                    guard paletteQuery != nil else { return .ignored }
                    pickHighlighted()
                    return .handled
                }
                .onKeyPress(.escape) {
                    if paletteQuery != nil { dismissed = draft; return .handled }
                    guard let text = recall.escape(draft: draft) else { return .ignored }
                    draft = text
                    return .handled
                }
                .onChange(of: session?.id) { _, _ in recall = PromptRecall() }
                .onChange(of: draft) { _, _ in if dismissed != draft { dismissed = nil }; highlighted = 0; notice = nil; loadFilesIfNeeded() }
            if voice.isListening {
                HStack(spacing: 6) {
                    // The notch's wave, in the theme's accent on the window's light wash.
                    VoiceWave(level: voice.level, tint: NSColor(SettingsTheme.accent))
                        .frame(width: VoiceWave.width, height: 16)
                    Text("\(voice.settled) \(Text(voice.volatile).foregroundStyle(.secondary))")
                        .font(.system(size: 12)).lineLimit(2)
                    if voice.settled.isEmpty && voice.volatile.isEmpty { Text("Listening…").font(.system(size: 12)).foregroundStyle(.secondary) }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(SettingsTheme.accentWash, in: .rect(cornerRadius: 8, style: .continuous))
            }
            if sessionTools, hero || session != nil, let bind = StartWork.chip(draft, picked: mentions.wrappedValue, unbound: unbound.wrappedValue, kind: session?.kind ?? newKind, session: session?.id) {
                BindChip(name: bind.name) { unbound.wrappedValue.insert(bind.ticket) }
            }
            let named = SessionMentions.kept(mentions.wrappedValue, in: draft)
            if !attachments.isEmpty || !named.isEmpty {
                HStack(spacing: 6) {
                    // What `@` picked, as the message will carry it: × takes it out of the words too.
                    ForEach(named, id: \.self) { m in
                        HStack(spacing: 4) {
                            Image(systemName: m.ref.source.symbol).font(.system(size: 10)).foregroundStyle(SettingsTheme.accent)
                            Text(Self.chipTitle(m, card: MentionSources.card(m.ref))).font(.system(size: 11)).lineLimit(1)
                            Button { unmention(m) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .frame(maxWidth: 220)
                        .background(SettingsTheme.accentWash, in: Capsule())
                        .help(SessionMentions.written(m.token))
                    }
                    ForEach(Array(zip(Attachments.names(attachments), attachments)), id: \.1) { name, url in
                        HStack(spacing: 4) {
                            if Self.isFolder(url) {
                                // A dropped folder is its path.
                                Image(systemName: "folder").font(.system(size: 10))
                            } else if SessionImages.isImage(url), let thumb = NSImage(contentsOf: url) {
                                Image(nsImage: thumb).resizable().scaledToFill().frame(width: 18, height: 18).clipShape(.rect(cornerRadius: 4))
                            } else {
                                Image(systemName: "paperclip").font(.system(size: 10))
                            }
                            Text(Self.isFolder(url) ? SessionPictures.folderLabel(url) : name).font(.system(size: 11)).lineLimit(1)
                            Button { attachments.removeAll { $0 == url } } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.quaternary.opacity(0.6), in: Capsule())
                        .help(url.path)
                    }
                    if !attachments.isEmpty { Text("Type @ to mention one").font(.system(size: 10)).foregroundStyle(.tertiary) }
                }
            }
            HStack(spacing: 2) {
                ComposerChip(open: false, help: "Attach files: they are listed here, mention one with @", chevron: false, padding: 7) { attach() } label: {
                    Image(systemName: "paperclip")
                }
                if hero, sessionTools {
                    // Compare: the first message also goes to another engine, each in a worktree of its own.
                    ComposerChip(open: choosingCompare || compareWith.wrappedValue != nil,
                                 help: "Send the first message to two engines at once, each in its own worktree", chevron: compareWith.wrappedValue == nil) {
                        choosingCompare.toggle()
                    } label: {
                        Image(systemName: "rectangle.split.2x1")
                        if let other = compareWith.wrappedValue { Text("vs \(other.displayName)") }
                    }
                    .popover(isPresented: $choosingCompare, arrowEdge: .bottom) {
                        PopoverList(title: "Compare with", titleDetail: "each in its own worktree",
                                    rows: [PopoverListRow(id: "none", title: "No comparison")]
                                        + AgentKind.allCases.filter { $0 != newKind }.map { PopoverListRow(id: $0.rawValue, title: $0.displayName) },
                                    chosen: compareWith.wrappedValue?.rawValue ?? "none", width: 260) { id in
                            compareWith.wrappedValue = AgentKind(rawValue: id)
                            choosingCompare = false
                        }
                    }
                }
                if hero, sessionTools, Self.offersCoordinator(newKind) {
                    ComposerChip(open: coordinator.wrappedValue,
                                 help: "Start a coordinator: it plans, keeps a Work list and proposes threads you start", chevron: false) {
                        coordinator.wrappedValue.toggle()
                    } label: {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                        if coordinator.wrappedValue { Text("Coordinator") }
                    }
                }
                if sessionTools {
                    // Dictation: a click opens the microphone, the next puts what was said in the field (a minute at most).
                    ComposerChip(open: voice.isListening, help: voice.isListening ? "Stop and put the words in the field" : "Dictate into the field (on this Mac)",
                                 chevron: false, padding: 7) { toggleDictation() } label: {
                        Image(systemName: voice.isListening ? "mic.fill" : "mic")
                    }
                }
                if sessionTools, let session {
                    // What was sent, here or anywhere: Jump to it, or Put back into the box. Nothing sends from it.
                    ComposerChip(open: showingSent, help: "Sent messages: find one, jump to it or put it back", chevron: false, padding: 7) {
                        showingSent.toggle()
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .popover(isPresented: $showingSent, arrowEdge: .top) {
                        SentMessagesPopover(sessions: sessionStore.sessions, current: session.id,
                                            onJump: { sid, prompt in showingSent = false; onJump(sid, prompt) },
                                            onPutBack: { text in showingSent = false; draft = text })
                    }
                }
                if sessionTools, case let stashed = stash.wrappedValue.list(row: stashRow), !stashed.isEmpty {
                    ComposerChip(open: choosingStash, help: "Drafts put aside with ⌘S: pick one to bring it back") { choosingStash.toggle() } label: {
                        Image(systemName: "tray.full")
                        Text(DraftStash.chip(stashed.count))
                    }
                    .popover(isPresented: $choosingStash, arrowEdge: .top) {
                        PopoverList(title: "Stashed", titleDetail: "newest first",
                                    rows: stashed.map { PopoverListRow(id: $0.id.uuidString, title: SentMessages.firstLine($0.text),
                                                                       detail: SentMessages.lines($0.text) > 1 ? "\(SentMessages.lines($0.text)) lines" : nil) },
                                    chosen: nil, width: 340,
                                    footer: AnyView(HStack(spacing: 4) { ListKeycap("⌘S"); Text("stashes the box; a pick brings it back") })) { id in
                            choosingStash = false
                            guard let uuid = UUID(uuidString: id),
                                  let text = stash.wrappedValue.restore(uuid, row: stashRow, current: draft) else { return }
                            draft = text
                        }
                    }
                }
                Rectangle().fill(.quaternary).frame(width: 1, height: 16).padding(.horizontal, 4)
                if let terminalName, session == nil {
                    Label("Terminal · \(terminalName)", systemImage: "terminal").foregroundStyle(.secondary)
                }
                if hero || session != nil {
                    #if !APPSTORE
                    engineChip
                    #endif
                    modelChip
                    if efforts.count > 1 { effortChip }
                    modeChip
                    if sessionTools, let autopilot { autopilotChip(autopilot) }
                    if sessionTools, let boost, let session { boostChip(boost, kind: session.kind) }
                    saverChip
                } else if terminalName != nil {
                    terminalChips
                }
                Spacer()
                if Self.isBusy(session?.status) {
                    ComposerChip(open: false, help: "Stop this turn (esc); what it waits on is denied", chevron: false, action: onStop) {
                        Text("Stop").foregroundStyle(.secondary)
                        ListKeycap("esc")
                    }
                    .keyboardShortcut(Self.stopShortcut(paletteOpen: paletteQuery != nil, recalling: recall.caption(sentHistory, draft: draft) != nil))
                    .padding(.trailing, 4)
                }
                if sessionTools, let onSendLater, session != nil { sendLaterChip(onSendLater) }
                // While it works, a message joins the turn or waits for the next.
                Button { submit(steer: Self.isBusy(session?.status)) } label: { Image(systemName: "arrow.up").fontWeight(.bold) }
                    .buttonStyle(.borderedProminent).tint(SettingsTheme.accent).clipShape(Circle())
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSend)
                    .help(Self.isBusy(session?.status) ? "Steer this turn now (⌘↩); ↩ queues for the next" : "Send (↩)")
            }
            .font(.system(size: 12))
            .animation(Motion.press(reduceMotion), value: Self.isBusy(session?.status))
        }
        .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 8)
        // A hairline ring and a soft drop, as the study lifts the card; no stroke.
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.background)
                .shadow(color: .black.opacity(0.08), radius: 0.5)
                .shadow(color: Color(red: 30 / 255, green: 20 / 255, blue: 70 / 255).opacity(0.07), radius: 10, y: 6)
        }
        // The whole card is the field's target: a click on its padding or beside the text puts the cursor in it. The
        // chips and buttons on it keep their own clicks (a child's gesture wins).
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture { fieldFocused = true }
        // The palette is laid out above the card, not overlaid on what sits
        // there: a thread behind it is an AppKit scroll view, which draws
        // over a SwiftUI overlay and left the list a few rows tall. One way
        // for the hero and a session; the thread gives up the room meanwhile.
        .safeAreaInset(edge: .top, spacing: 8) {
            if let q = paletteQuery {
                CommandPalette(commands: paletteRows, query: q, trigger: trigger, ranked: trigger == "@", highlighted: $highlighted) { pick($0) }
                    .frame(maxWidth: .infinity)
                    .transition(.opacity.combined(with: .scale(scale: Motion.scale(0.97, reduceMotion), anchor: .bottom)))
            }
        }
        .animation(Motion.pop(reduceMotion), value: paletteQuery == nil)
        // Files dropped on the box: pictures as thumbnails, other files as pills, a folder as its path.
        .overlay {
            if dropCount != nil {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(SettingsTheme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(SettingsTheme.accentWash, in: .rect(cornerRadius: 10, style: .continuous))
                    .overlay {
                        Label(SessionPictures.dropCaption(dropCount ?? 0), systemImage: "arrow.down.to.line")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(SettingsTheme.accent)
                    }
                    .padding(6)
                    .transition(.opacity)
            }
        }
        .animation(Motion.fade(reduceMotion), value: dropCount == nil)
        .background {
            if sessionTools {
                Button("Open the editor") { editingBig = true }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
            }
        }
        .sheet(isPresented: $editingBig) {
            PromptEditorSheet(draft: $draft, runsOn: runsOnLine,
                              canSend: { _ in canSend },
                              onSend: { editingBig = false; submit(steer: Self.isBusy(session?.status)) },
                              onClose: { editingBig = false })
        }
        .onDrop(of: [.fileURL], delegate: ComposerDrop(enabled: sessionTools, count: $dropCount) { url in
            if !attachments.contains(url) { attachments.append(url) }
        })
        .padding(hero ? 0 : 12)
        .frame(maxWidth: hero ? 640 : .infinity)
    }

    // MARK: - The context row: project and branch

    /// The send button's menu: Send at…, Send when another session finishes, Every weekday… (Settings → Sessions → Schedules).
    nonisolated static func laterRows(now: Date, finishing: [(UUID, String)]) -> [PopoverListRow] {
        ArmedSend.laterRows(now: now, finishing: finishing).map { PopoverListRow(id: $0.id, title: $0.title, detail: $0.detail) }
            + [PopoverListRow(id: "schedule", title: "Every weekday at 09:00…", detail: "a schedule", section: "Schedules")]
    }

    /// The boost menu's rows: the offered boosts (the picked one ticked), then Save as Boost from the draft.
    nonisolated static func boostRows(_ offered: [Boost], kind: AgentKind, draft: String) -> [PopoverListRow] {
        offered.map { PopoverListRow(id: $0.id, title: Boosts.title($0, kind: kind), detail: $0.secondOpinion ? "a fork, with this conversation" : nil,
                                     section: $0.id.hasPrefix("user.") ? "Yours" : "Boosts") }
            + (draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : [PopoverListRow(id: "save", title: "Save as Boost", symbol: "plus")])
    }

    private func boostChip(_ boost: Binding<Boost?>, kind: AgentKind) -> some View {
        let offered = Boosts.offered(user: boostStore.mine, kind: kind)
        return ComposerChip(open: choosingBoost || boost.wrappedValue != nil, help: "Boosts: one click adds an ask to the next message") {
            choosingBoost.toggle()
        } label: {
            Image(systemName: "wand.and.stars")
            if let picked = boost.wrappedValue { Text(Boosts.title(picked, kind: kind)).lineLimit(1) }
        }
        .popover(isPresented: $choosingBoost, arrowEdge: .top) {
            PopoverList(title: "Boosts", titleDetail: "the next message only", rows: Self.boostRows(offered, kind: kind, draft: draft),
                        chosen: boost.wrappedValue?.id, width: 320) { id in
                choosingBoost = false
                if id == "save" { if let mine = Boosts.make(from: draft) { boostStore.save(mine) }; return }
                guard let picked = offered.first(where: { $0.id == id }) else { return }
                if picked.secondOpinion { onSecondOpinion?(); return }
                boost.wrappedValue = boost.wrappedValue?.id == id ? nil : picked
            }
        }
    }

    private func autopilotChip(_ settings: Binding<Autopilot.Settings>) -> some View {
        ComposerChip(open: choosingAutopilot || settings.wrappedValue.on, help: "Autopilot: answers within its folder's scope; the rest asks you") {
            choosingAutopilot.toggle()
        } label: {
            Image(systemName: "airplane")
            if settings.wrappedValue.on { Text("Autopilot") }
        }
        .popover(isPresented: $choosingAutopilot, arrowEdge: .top) { AutopilotSheet(settings: settings, log: autopilotLog) }
    }

    private func sendLaterChip(_ arm: @escaping (ArmedSend) -> Void) -> some View {
        ComposerChip(open: choosingLater, help: "Send later: at a time, or when another session finishes", chevron: true, padding: 7) {
            choosingLater.toggle()
        } label: {
            Image(systemName: "clock")
        }
        .popover(isPresented: $choosingLater, arrowEdge: .top) {
            PopoverList(title: "Send later", titleDetail: "once, by itself",
                        rows: Self.laterRows(now: Date(), finishing: finishing), chosen: nil, width: 320,
                        footer: AnyView(Text("Any message of yours, or Cancel, takes it away."))) { id in
                choosingLater = false
                if id == "schedule" { islandState.openSettings(at: .sessions); return }
                let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !typed.isEmpty, let send = ArmedSend.later(id, text: typed, now: Date(), finishing: finishing) else { return }
                arm(send)
            }
        }
        .padding(.trailing, 4)
    }

    private var folder: URL? { session?.cwd ?? newFolder }

    private var contextRow: some View {
        HStack(spacing: 16) {
            if hero {
                // The direct build opens Open project, the repositories
                // found; the App Store's sandbox can't look through
                // ~/Developer, so it keeps the list and the open panel.
                Button {
                    #if APPSTORE
                    choosingProject.toggle()
                    #else
                    openingProject = true
                    #endif
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder")
                        Text(newFolder?.lastPathComponent ?? "Choose a project").fontWeight(.semibold)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(newFolder?.path ?? "The folder the agent works in")
                .popover(isPresented: $choosingProject, arrowEdge: .top) {
                    ProjectPicker(current: newFolder) { url in newFolder = url; choosingProject = false }
                }
                .sheet(isPresented: $openingProject) {
                    NewProjectSheet(current: newFolder, onNoProject: { newFolder = ProjectPicker.newChatFolder() },
                                    onFolder: { folder in ProjectPicker.remember(folder); newFolder = folder }) { _, folder in
                        ProjectPicker.remember(folder)
                        newFolder = folder
                    }
                }
            } else if let folder {
                Label(folder.lastPathComponent, systemImage: "folder").fontWeight(.semibold).help(folder.path)
            }
            if let folder, !ProjectPicker.isChatFolder(folder) {
                BranchMenu(folder: folder, busy: Self.isBusy(session?.status), draft: draft,
                           onWorktree: { url in if hero { newFolder = url } else { onNewSessionIn(url) } },
                           onLinked: onLinked, ticket: session.flatMap { runController.task(forSession: $0.id) })
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
    }

    // MARK: - Model, harness, effort, mode

    private var kind: AgentKind { session?.kind ?? newKind }
    // A new session starts on what Settings → Sessions says, until a chip says otherwise.
    private var chosenModel: String? { session.map { $0.chosenModel } ?? newModel.wrappedValue ?? SessionsSettings.defaultModel(kind) }
    private var chosenEffort: String? { session.map { $0.effort } ?? newEffort.wrappedValue ?? SessionsSettings.defaultEffort(kind) }
    private var mode: String { session?.mode ?? newMode.wrappedValue ?? SessionsSettings.defaultMode(kind) }

    /// Each harness's models: the session's own report for its harness, the catalog for the rest.
    private var pickerModels: [AgentKind: [AgentModel]] {
        var all: [AgentKind: [AgentModel]] = [:]
        // OpenCode only once installed (Labs: Session tools).
        for k in AgentKind.allCases where k != .opencode || (sessionTools && installs.opencode) {
            all[k] = agentCatalog.models(for: k)
        }
        if let session, !session.models.isEmpty { all[session.kind] = session.models }
        return all
    }

    private var models: [AgentModel] { pickerModels[kind] ?? [] }
    private var model: AgentModel? { models.first { $0.id == (chosenModel ?? "default") } }
    private var efforts: [(id: String, label: String, detail: String)] { Self.efforts(kind, model: model) }

    private var modelChip: some View {
        ComposerChip(open: picking, help: "The model, and before the first message the harness") { picking.toggle() } label: {
            HarnessLogo(kind: kind, size: 14)
            Text(ModelNames.chip(chosen: chosenModel, effort: nil, kind: kind, models: models))
        }
        .onChange(of: picking) { _, open in if open { favourites = ModelFavourites.current } }
        .popover(isPresented: $picking, arrowEdge: .top) {
            ModelPicker(models: pickerModels, sessionStarted: session != nil, kind: kind, chosen: chosenModel,
                        effortLink: efforts.count > 1 ? PopoverLink(label: "Effort", value: Self.effortLinkValue(kind, effort: chosenEffort)) {
                            picking = false
                            choosingEffort = true
                        } : nil,
                        onNewSession: onNewSessionWith.map { open in { (k: AgentKind) in picking = false; open(k) } },
                        starred: favourites,
                        onStar: sessionTools ? { key in
                            favourites = ModelFavourites.toggled(favourites, key)
                            ModelFavourites.save(favourites)
                        } : nil) { k, model in
                if session == nil {
                    if k != newKind {
                        newKind = k; newMode.wrappedValue = nil; newEffort.wrappedValue = nil
                        // The other CLI, paid the same way.
                        newEngine.wrappedValue = k == .opencode ? nil : newEngine.wrappedValue.map { HarnessChoice(agent: k).paying($0.payment) }
                    }
                    newModel.wrappedValue = model
                } else {
                    onModel(model)
                }
                picking = false
            }
        }
    }

    /// The engine, as every engine menu draws it (`HarnessApple.dc.html`
    /// panel 1): the hero picks who pays for the new session; a session
    /// shows what it runs on.
    @ViewBuilder private var engineChip: some View {
        if let session {
            if let harness = session.harness, harness.usesKey {
                RunEngineLabel(choice: harness, size: 12).font(.system(size: 12)).foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .help("This session's turns are billed to your \(harness.provider?.keyVendor ?? "") key")
            }
        } else if newKind == .opencode {
            // OpenCode rides its own sign-in and providers: nothing to pick here.
            EmptyView()
        } else {
            let c = runController.choices()
            HarnessEngineMenu(label: "Runs on", selection: newEngine.wrappedValue ?? HarnessChoice(agent: newKind),
                              items: EngineMenus.composerItems(c.menu()),
                              onPick: { picked in
                                  guard let picked, let k = picked.agentKind else { return }
                                  if k != newKind { newKind = k; newMode.wrappedValue = nil; newEffort.wrappedValue = nil; newModel.wrappedValue = nil }
                                  newEngine.wrappedValue = picked
                              },
                              onAddKey: { keySheet = $0 })
                .help("Who pays for this session: your subscription, or your API key")
                .task { signIn.refresh() }
                .sheet(item: $keySheet) { HarnessKeySheet(choice: $0) }
        }
    }

    /// Effort, a chip of its own: the bars fill with the level.
    private var effortChip: some View {
        ComposerChip(open: choosingEffort, help: "How long the model thinks") { choosingEffort.toggle() } label: {
            Image(systemName: "cellularbars", variableValue: Self.effortFill(kind, effort: chosenEffort))
            Text(Self.effortWord(kind, effort: chosenEffort))
        }
        .popover(isPresented: $choosingEffort, arrowEdge: .top) {
            let name = model.map(ModelNames.label) ?? kind.displayName
            PopoverList(title: "Effort", titleDetail: name,
                        rows: Self.effortRows(kind, levels: efforts),
                        chosen: chosenEffort ?? "default", width: 330,
                        footer: AnyView(Text(Self.effortNote(kind, model: name)).fixedSize(horizontal: false, vertical: true))) { id in
                let e = id == "default" ? nil : id
                if session == nil { newEffort.wrappedValue = e } else { onEffort(e) }
                choosingEffort = false
            }
        }
    }

    private var saverChip: some View {
        let on = saver.wrappedValue.packs.count
        return ComposerChip(open: saving,
                            help: on == 0 ? "Token saver: off" : "Token saver: \(on) on, about \(TokenSaver.estimate(saver.wrappedValue.packs, level: saver.wrappedValue.level))% fewer tokens") {
            saving.toggle()
        } label: {
            Image(systemName: "leaf")
            Text("Saver")
            if on > 0 { Text("\(on)").font(.system(size: 10, weight: .semibold)).padding(.horizontal, 5).background(.quaternary, in: Capsule()) }
        }
        .popover(isPresented: $saving, arrowEdge: .top) { SaverPopover(state: saver) }
    }

    private var modeChip: some View {
        ComposerChip(open: choosingMode, help: "What the agent may do without asking") { choosingMode.toggle() } label: {
            Image(systemName: Self.modeSymbol(mode))
                .foregroundStyle(Self.isFullAccess(mode) ? Color(hex: BotState.approval.hex) : .secondary)
            Text(Self.modeChip(kind, mode: mode))
        }
        .popover(isPresented: $choosingMode, arrowEdge: .top) {
            PopoverList(title: "Permissions", rows: Self.modeRows(kind), chosen: mode, width: 360,
                        footer: Self.cyclesModes(kind) ? AnyView(Self.modeCycleNote) : nil) { id in
                setMode(id)
                choosingMode = false
            }
        }
    }

    /// The mode list's foot for Claude Code: true only because the field takes ⇧⇥.
    static var modeCycleNote: some View {
        HStack(spacing: 4) { ListKeycap("⇧⇥"); Text("cycles the first four, as in the terminal.") }
    }

    /// Shift-Tab as AppKit sends it: the back-tab character.
    static let backTab = KeyEquivalent("\u{19}")

    private func setMode(_ id: String) {
        if session == nil { newMode.wrappedValue = id } else { onMode(id) }
    }

    /// A terminal session's model and effort go to it as Claude Code's own
    /// commands, through the mod; its mode is the terminal's ⇧⇥.
    @ViewBuilder private var terminalChips: some View {
        ComposerChip(open: terminalModel, help: "Sends /model to the terminal session") { terminalModel.toggle() } label: {
            HarnessLogo(kind: .claudeCode, size: 14)
            Text("Model")
        }
        .popover(isPresented: $terminalModel, arrowEdge: .top) {
            PopoverList(title: "Model", titleDetail: "sent as /model",
                        rows: ModelFavourites.ordered(AgentKind.claudeCode.builtInModels.filter { $0.id != "default" }, kind: .claudeCode,
                                                      starred: ModelFavourites.current).enumerated()
                            .map { PopoverListRow(id: $1.id, title: $1.label, key: $0 + 1) },
                        chosen: nil) { id in
                onTerminalCommand(Self.terminalCommand(model: id))
                terminalModel = false
            }
        }
        ComposerChip(open: terminalEffort, help: "Sends /effort to the terminal session") { terminalEffort.toggle() } label: {
            Image(systemName: "cellularbars", variableValue: 0.5)
            Text("Effort")
        }
        .popover(isPresented: $terminalEffort, arrowEdge: .top) {
            PopoverList(title: "Effort", titleDetail: "sent as /effort",
                        rows: Self.effortRows(.claudeCode, levels: Self.efforts(.claudeCode).filter { $0.id != "default" }),
                        chosen: nil) { id in
                onTerminalCommand(Self.terminalCommand(effort: id))
                terminalEffort = false
            }
        }
        HStack(spacing: 6) {
            Image(systemName: "lock")
            Text("Mode in terminal")
        }
        .font(.system(size: 12)).foregroundStyle(.secondary)
        .padding(.horizontal, 9).frame(height: 26)
        .help("A terminal session's mode is changed there, with Shift-Tab")
    }

    // MARK: - The slash palette

    /// The session's commands with the catalog's descriptions, or the catalog
    /// alone (a terminal row, the hero, or a session that has not reported yet).
    private var commands: [AgentCommand] {
        let own = session?.commands ?? []
        if session?.kind == .codex || (hero && newKind == .codex) { return own }
        return AgentSessionStore.commands(reported: own, catalog: catalog)
    }

    /// An open `@`: the project's files (and anything attached), ranked.
    private var atQuery: String? { dismissed == draft ? nil : FileMentions.query(in: draft) }
    /// An open `+` in a session (Labs: Session tools): the other sessions.
    private var plusQuery: String? {
        guard sessionTools, session != nil, dismissed != draft, atQuery == nil else { return nil }
        return CommandPalette.query(in: draft, trigger: "+")
    }
    /// Which trigger is open: `@` for files, `+` for sessions, `/` for commands.
    private var trigger: Character { atQuery != nil ? "@" : plusQuery != nil ? "+" : "/" }

    private var paletteRows: [AgentCommand] {
        if let q = atQuery {
            let attached = Attachments.commands(attachments).filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) }
            let found = FileMentions.rank(files, query: q).map { path in
                let dir = path.hasSuffix("/") ? String(path.dropLast()) : path
                let parent = (dir as NSString).deletingLastPathComponent
                return AgentCommand(name: FileMentions.inserted(path), description: parent.isEmpty ? "Project root" : parent, isSkill: false,
                                    symbol: path.hasSuffix("/") ? "folder" : "doc")
            }
            let candidates = SessionMentions.rank(MentionSources.candidates(query: q, folder: folder, session: session?.id), query: q)
            let mentioned = candidates.map { c in
                AgentCommand(name: c.token, description: "\(c.title) · \(c.detail)", isSkill: false, symbol: c.symbol, mention: c.ref)
            }
            // A pull request the poll knows in this repository says more than its `#N`: that row goes.
            let polled = Set(candidates.compactMap { if case .pull(let id) = $0.ref { id } else { nil } })
            let slug = folder.flatMap { githubMentions.repositories[$0.path] }.map { $0.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
            let github = GitHubRef.rank(refs, query: q)
                .filter { ref in !(ref.kind == .pull && slug.map { polled.contains("\($0)#\(ref.number)") } == true) }
                .map { ref in
                    AgentCommand(name: "#\(ref.number)", description: "\(ref.title) · \(ref.kind == .issue ? "Issue" : "Pull request")", isSkill: false,
                                 symbol: ref.kind == .issue ? Self.issueSymbol : Self.pullSymbol)
                }
            // A number is most likely an issue or a pull request: those first (PandaCode's order).
            let strong = FileMentions.leading(found.map(\.name), query: q)
            return SessionMentions.arrange(attached: attached, files: found, strongFiles: strong, github: github, mentions: mentioned,
                                           lead: SessionMentions.lead(q), query: q)
        }
        if let q = plusQuery {
            return SessionMentions.sessionCandidates(AgentSessionStore.listed(sessionStore.sessions), excluding: session?.id, query: q).map { c in
                AgentCommand(name: String(c.token.dropFirst()), description: c.detail, isSkill: false, symbol: c.symbol, mention: c.ref)
            }
        }
        let found = CommandPalette.filter(commands, query: paletteQuery ?? "")
        guard sessionTools else { return found }
        // Saved prompts under `/`, the project's first (Settings → Sessions → Snippets).
        let q = (paletteQuery ?? "").lowercased()
        let snippets = Snippets.offered(snippetStore.all, folder: folder).filter { s in
            q.isEmpty || Snippets.command(s).hasPrefix(q) || s.name.lowercased().contains(q)
        }.map { s in
            AgentCommand(name: Snippets.command(s), description: "\(s.name) · snippet", isSkill: false, symbol: "text.quote", snippet: s.id)
        }
        return snippets + found
    }

    /// Open while the draft's last line ends in `/something` or `@something` and the user has not closed it.
    private var paletteQuery: String? {
        guard dismissed != draft else { return nil }
        return atQuery ?? plusQuery ?? CommandPalette.query(in: draft, trigger: "/")
    }

    static let issueSymbol = "smallcircle.filled.circle"
    static let pullSymbol = "arrow.triangle.pull"

    /// The files, and GitHub's open issues and pull requests, are read on the
    /// keystroke that opens `@`, once per folder.
    private func loadFilesIfNeeded() {
        guard let typed = atQuery, let folder else { return }
        guard filesFor != folder else { return searchRefs(typed, in: folder) }
        filesFor = folder
        Task { files = await FileMentions.list(folder) }
        Task {
            let found = await GitHubRef.load(folder)
            let repo = found.isEmpty ? nil : await ComposerGit.repository(folder)?.url
            refs = found
            githubMentions.set(found, repository: repo, for: folder)
        }
    }

    /// Nothing listed is what was typed: the machine searches it, a moment after the last letter.
    private func searchRefs(_ typed: String, in folder: URL) {
        refSearch?.cancel()
        guard GitStore.hasMachine, typed.count >= 3, !refs.isEmpty, GitHubRef.rank(refs, query: typed).isEmpty else { return }
        refSearch = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let found = await GitHubRef.search(typed, folder).filter { ref in !refs.contains { $0.number == ref.number } }
            guard !Task.isCancelled, !found.isEmpty, filesFor == folder else { return }
            refs += found
            githubMentions.set(refs, repository: githubMentions.repositories[folder.path], for: folder)
        }
    }

    private func pickHighlighted() {
        let rows = paletteRows
        guard paletteQuery != nil, !rows.isEmpty else { return }
        pick(rows[min(highlighted, rows.count - 1)])
    }

    private func pick(_ command: AgentCommand) {
        if let id = command.snippet, let s = snippetStore.all.first(where: { $0.id == id }) {
            // The `/query` line becomes the snippet's words, its placeholders filled from this session.
            var lines = draft.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            lines[lines.count - 1] = Snippets.fill(s.text, snippetValues)
            draft = lines.joined(separator: "\n")
            highlighted = 0
            return
        }
        if let ref = command.mention, case .session = ref {
            // `+name`: the session's last reply and files go with the message, once.
            draft = CommandPalette.insert(command.name, into: draft, trigger: "+")
            let token = "+" + command.name
            if !mentions.wrappedValue.contains(where: { $0.token == token }) {
                mentions.wrappedValue.append(SessionMention(token: token, ref: ref))
            }
            highlighted = 0
            return
        }
        if let ref = command.mention {
            draft = FileMentions.replacing(in: draft, with: "@" + command.name)
            if !mentions.wrappedValue.contains(where: { $0.token == command.name }) {
                mentions.wrappedValue.append(SessionMention(token: command.name, ref: ref))
            }
            highlighted = 0
            return
        }
        if command.symbol == Self.issueSymbol || command.symbol == Self.pullSymbol {
            draft = FileMentions.replacing(in: draft, with: command.name)
            highlighted = 0
            return
        }
        draft = CommandPalette.insert(command.name, into: draft, trigger: trigger)
        highlighted = 0
    }

    /// What a snippet's placeholders name in this session: its ticket, branch, pull request and folder.
    private var snippetValues: [String: String] {
        let task = session.flatMap { runController.task(forSession: $0.id) }
        let board = boardStore.board
        return Snippets.values(ticket: task.flatMap { board.displayId(of: $0) }, title: task?.title,
                               branch: session?.agentSessionId.flatMap { gitContext.contexts[$0]?.branch },
                               pr: session?.linkedPullRequest ?? task?.pullRequest?.url, folder: folder)
    }

    /// A chip's words: a ticket's, pull request's or issue's title; a thread's token (its card's title is who wrote it).
    nonisolated static func chipTitle(_ m: SessionMention, card: MentionCardModel?) -> String {
        guard let card, m.ref.source != .slack, m.ref.source != .teams else { return SessionMentions.written(m.token) }
        return card.title
    }

    /// The composer's microphone: its own take, never while Writing or Ask listens.
    private var voice: AskVoice { composerVoice }

    private func toggleDictation() {
        let v = voice
        if v.isListening {
            Task { if let words = await v.end() { draft = ComposerVoice.appending(words, to: draft) } }
            return
        }
        v.onEnded = { words in if let words { draft = ComposerVoice.appending(words, to: draft) } }
        Task { if await v.begin() { v.latch() } }
    }

    /// A mention's chip closed: its token leaves the words, and the pick goes.
    private func unmention(_ m: SessionMention) {
        draft = SessionMentions.removing(m.token, from: draft)
        mentions.wrappedValue.removeAll { $0.token == m.token }
    }

    /// ↩ and the send button: what must be asked first is asked (Labs: Session tools), else it goes.
    private func submit(steer: Bool = false, keyAsked: Bool = false, coldAsked: Bool = false) {
        // A key-like string goes nowhere before the user says so, once per session and key.
        if sessionTools, !keyAsked, case let held = SecretLike.held(draft, allowed: allowedKeys[keyRow] ?? SecretLike.Allowed()), !held.isEmpty {
            notice = .secret(held, steer: steer)
            return
        }
        if sessionTools, !steer, !coldAsked, onCompactThenSend != nil, let s = session,
           let ask = ColdCache.ask(kind: s.kind, idle: s.status == .idle, lastTurnEnded: s.turnEndedAt ?? s.lastActivity,
                                   now: Date(), used: s.contextUsed, window: s.contextWindow) {
            notice = .cold(ask)
            return
        }
        notice = nil
        if steer { onSteer() } else { onSend() }
    }

    /// The question over the box, in the study's notice: its words and its two answers.
    @ViewBuilder private func noticeView(_ notice: ComposerNotice) -> some View {
        switch notice {
        case .cold(let ask):
            ComposerNoticeCard(symbol: "clock", tint: Color(hex: BotState.approval.hex), title: ColdCache.title(ask),
                               detail: ColdCache.detail(ask)) {
                Button("Compact and send") { self.notice = nil; onCompactThenSend?() }
                    .buttonStyle(.borderedProminent).tint(SettingsTheme.accent)
                Button("Send anyway") { submit(coldAsked: true) }
                HStack(spacing: 4) { ListKeycap("⌥↩"); Text("compacts") }.font(.system(size: 11)).foregroundStyle(.secondary)
            }
        case .secret(let held, let steer):
            ComposerNoticeCard(symbol: "key", tint: Color(hex: BotState.error.hex), title: SecretLike.title(held),
                               detail: SecretLike.detail(held, agent: agentName)) {
                Button("Take it out") {
                    let found = SecretLike.matches(in: draft).filter { m in held.contains { $0.fingerprint == m.fingerprint } }
                    self.notice = nil
                    draft = SecretLike.takingOut(found, from: draft)
                }
                .buttonStyle(.borderedProminent).tint(SettingsTheme.accent)
                Button("Send anyway") {
                    allowedKeys[keyRow, default: SecretLike.Allowed()].allow(held)
                    submit(steer: steer, keyAsked: true)
                }
            }
        }
    }

    /// What the message runs on, as the chips say it: the editor's header.
    private var runsOnLine: String {
        if terminalName != nil, session == nil { return "Terminal · \(terminalName ?? "")" }
        var parts = [ModelNames.chip(chosen: chosenModel, effort: nil, kind: kind, models: models)]
        if efforts.count > 1 { parts.append(Self.effortWord(kind, effort: chosenEffort)) }
        parts.append(Self.modeChip(kind, mode: mode))
        return parts.joined(separator: " · ")
    }

    /// Whose Send anyway counts: this session, the terminal session, or the hero.
    private var keyRow: String { session?.id.uuidString ?? terminalName.map { "terminal:" + $0 } ?? "hero" }

    /// Who the words would go to, as the key's notice names it.
    private var agentName: String {
        if let session { return session.kind.displayName }
        return terminalName != nil ? AgentKind.claudeCode.displayName : newKind.displayName
    }

    /// A dropped folder: shown as its path, sent as one.
    static func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? url.hasDirectoryPath
    }

    /// What ↑ steps through: this session's prompts and the rewound ones, newest first.
    private var sentHistory: [SentPrompt] {
        guard sessionTools, let session else { return [] }
        return SentPrompt.history(session.messages, rewound: session.rewound)
    }

    private var canSend: Bool {
        if hero { return Self.heroCanSend(draft: draft, folder: newFolder) }
        if terminalName != nil { return !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return AgentsView.canSend(draft: draft, status: session?.status ?? .ended)
    }

    private var placeholder: String {
        if hero { return "Describe a task…" }
        if session?.pendingApproval?.kind == .plan { return "Reply, or comment on the plan" }
        if Self.isBusy(session?.status) { return "Queue a follow-up · ⌘↩ steers now" }
        if let terminalName { return "Message the terminal session in \(terminalName)…" }
        return "Message \(session?.kind.displayName ?? "the agent")…"
    }

    private func attach() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { for url in panel.urls where !attachments.contains(url) { attachments.append(url) } }
    }
}

/// Files dragged onto the window's composer (Labs: Session tools): the count while over it, each
/// file's URL once dropped, added to the attachments as the paperclip adds them.
private struct ComposerDrop: DropDelegate {
    let enabled: Bool
    @Binding var count: Int?
    let onURL: @MainActor (URL) -> Void

    func validateDrop(info: DropInfo) -> Bool { enabled && info.hasItemsConforming(to: [.fileURL]) }

    func dropEntered(info: DropInfo) {
        guard validateDrop(info: info) else { return }
        count = info.itemProviders(for: [.fileURL]).count
    }

    func dropExited(info: DropInfo) { count = nil }

    func performDrop(info: DropInfo) -> Bool {
        count = nil
        guard validateDrop(info: info) else { return false }
        let deliver = onURL
        for provider in info.itemProviders(for: [.fileURL]) {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in deliver(url) }
            }
        }
        return true
    }
}

/// What ↩ held back to ask first (Labs: Session tools).
enum ComposerNotice: Equatable {
    /// The prompt cache went cold over a big context (`ColdCache`).
    case cold(ColdCache.Ask)
    /// Key-like strings in the words (`SecretLike`): shown masked only; `steer` is how ↩ meant to send.
    case secret([SecretLike.Match], steer: Bool)
}

/// A question over the composer (GxComposer.dc.html, pins 27 and 28): a glyph in its colour, the
/// words, and its answers; a hairline in that colour round a white card.
struct ComposerNoticeCard<Actions: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(tint).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) { actions() }.controlSize(.small).padding(.top, 5)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(.background, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tint.opacity(0.45), lineWidth: 1))
    }
}
