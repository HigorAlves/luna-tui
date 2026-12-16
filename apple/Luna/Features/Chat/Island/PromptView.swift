import SwiftUI
import LunaDesign
import BuddyEngine

/// Chat (`.prompt`, and `.conversation` once it is going): ask the buddy
/// anything (docs/design/island/island-redesign.html, "Chat"; the canvas's
/// NotchChat board). Fresh, "What can I do for you?", the window "this"
/// would read, three suggestions from Luna's own state (1–3) and the
/// composer: Ask | Do, the engine chip, ⌃⌥A (held here, or Talk to Chat's
/// key anywhere, types what is said into the field). Going, the conversation at the
/// session's height: an answer about Luna as the Inbox's rows, who answered
/// and how fast under every reply, "Ask Claude ↻", Copy, an answer made into
/// tickets (shown first, kept on Keep) or a session's composer, and a DO
/// line handing an action to Luna Actions. Every privacy rule stays
/// `AssistantService`'s: this view only says them.
struct PromptView: View {
    var state: IslandState
    /// Where the next message would go; a snapshot passes its own.
    var route: AssistantRoute? = nil
    /// The engine menu's lines; a snapshot passes its own.
    var engines: [NotchChat.Engine]? = nil
    /// Who "Ask … ↻" would ask; a snapshot passes its own.
    var other: AssistantEngine?? = nil
    /// The queue the rows come from; a snapshot hands the deck its own.
    @Environment(InboxDeck.self) private var inbox
    @Environment(ChatDeck.self) private var deck
    @Environment(AskController.self) private var ask
    @Environment(IslandDrafts.self) private var drafts
    /// Drawn still, for a snapshot: the transcript without its scroll view
    /// and the field as its placeholder, which `ImageRenderer` cannot draw.
    var still = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The mic is held down, since then.
    @State private var micPressedAt: Date?
    /// A click left the mic listening: the next click stops it.
    @State private var micLatched = false

    private var accent: Color { Color(hex: state.theme.island) }
    /// The buddy's colour lightened for text and washes on black.
    private var accentText: Color { NotchInk.text(state.theme.island) }
    private var buddyName: String { state.buddySettings.buddy.displayName }
    private var nextRoute: AssistantRoute { route ?? deck.nextRoute }

    /// Who answered last, else who would answer next.
    nonisolated static func badge(history: [ChatMessage], next: AssistantRoute) -> AssistantEngine? {
        history.last { $0.role == .assistant && $0.offer == nil }?.engine ?? next.engine
    }

    var body: some View {
        let fresh = state.chatHistory.isEmpty
        VStack(alignment: .leading, spacing: 7) {
            if fresh {
                freshTop
                suggestionList
                Spacer(minLength: 0)
            } else {
                if let chip = chip, chip.read { chipView(chip) }
                transcript.frame(maxHeight: .infinity)
            }
            if case .unavailable(let reason) = nextRoute { unavailable(reason) } else { composer(compact: !fresh) }
        }
        // Over the conversation's right, clear of the chip that opened it.
        .overlay(alignment: .topTrailing) { if state.chatEngineMenu { engineMenu } }
        .animation(Motion.fade(reduceMotion), value: state.chatEngineMenu)
        .padding(.leading, IslandConst.contentLeading - IslandContentView.sideInset)
        .padding(.trailing, 8)
        .padding(.top, 2).padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            focused = true
            deck.prewarm()
        }
        // The field is one view, fresh or going, but a move can still leave
        // the caret behind; so can the engine menu, whose list takes it.
        .onChange(of: fresh) { refocus() }
        .onChange(of: state.chatEngineMenu) { _, open in if !open { refocus() } }
        // A take into the field ended: the caret back in it, with what was said.
        .onChange(of: ask.voice.isListening) { _, on in if !on { refocus() } }
        // Left mid-take (another tab, the island closed): `ChatDeck` drops
        // the take; the mic's own state goes with the view.
        .onDisappear {
            micLatched = false
            micPressedAt = nil
        }
    }

    // MARK: - A fresh chat

    private var chip: NotchChat.Chip? {
        NotchChat.chip(context: state.promptContext, frontApp: state.lastExternalApp?.localizedName)
    }

    private var freshTop: some View {
        HStack(spacing: 8) {
            Text("What can I do for you?").font(.system(size: 14, weight: .semibold)).foregroundStyle(accentText)
                .lineLimit(1).layoutPriority(1)
            Spacer(minLength: 8)
            if let chip { chipView(chip) }
        }
        .frame(minHeight: 24)
    }

    /// What "this" would read, or what was read: the privacy rule, made
    /// visible. Why a window's text was not read, or that Claude or Codex
    /// would get its name only, takes the note's place.
    private func chipView(_ chip: NotchChat.Chip) -> some View {
        #if APPSTORE
        let canRead = false
        #else
        let canRead = true
        #endif
        let note = NotchChat.chipNote(context: state.promptContext, next: nextRoute.engine, preference: state.assistantEngine,
                                      refusal: state.windowTextNote, canRead: canRead) ?? chip.note
        return HStack(spacing: 6) {
            Image(systemName: state.promptContext.map { if case .file = $0 { "doc" } else { "macwindow" } } ?? "macwindow")
                .font(.system(size: 9.5, weight: .semibold))
            Text(chip.label).lineLimit(1).truncationMode(.middle)
            Text("· \(note)").foregroundStyle(NotchInk.tertiary).lineLimit(1).layoutPriority(1)
            if chip.read {
                Button {
                    state.promptContext = nil
                    state.windowTextNote = nil
                } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(NotchInk.secondary)
                }
                .buttonStyle(.plain)
                .help("Leave this out of the chat")
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(Color.white.opacity(0.85))
        .padding(.horizontal, 9).frame(height: 24)
        .background(chip.read ? accent.opacity(0.18) : Color.white.opacity(0.10), in: .capsule)
    }

    private var suggestionList: some View {
        // Kept by the deck, which 1–3 pick from: worked out again only when
        // what they are drawn from changes.
        let list = deck.suggestions(route: nextRoute)
        return VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, s in
                SuggestionRow(suggestion: s, key: i + 1) { deck.pick(s) }
                    .disabled(state.chatWaiting || nextRoute.engine == nil)
            }
        }
    }

    // MARK: - A conversation

    private var lines: some View {
        let lastReply = state.chatHistory.last { $0.role == .assistant && $0.offer == nil }?.id
        let lastAbout = state.chatHistory.last { $0.role == .assistant && $0.about != nil }?.id
        return VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(state.chatHistory.enumerated()), id: \.element.id) { i, msg in
                        message(msg, at: i, last: msg.id == lastReply, rows: msg.id == lastAbout).id(msg.id)
                    }
                    // Until the reply's first words are in.
                    if state.chatWaiting && state.chatHistory.last?.isStreaming != true {
                        TypingDotsView(color: accent).id("typing")
                    }
                    if let error = state.chatError {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(error).font(.system(size: 11.5)).foregroundStyle(NotchInk.text(BotState.error.hex))
                            if let other = state.chatAskOther {
                                ChatAct(title: NotchChat.askLabel(other), accent: accentText) {
                                    Task { await deck.askOther() }
                                }
                            }
                        }
                        .id("error")
                    }
                    // What following the conversation scrolls to: under the
                    // newest message, the dots and an error.
                    Color.clear.frame(height: 0).id(Self.foot)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
    }

    @ViewBuilder
    private var transcript: some View {
        if still {
            lines.frame(maxHeight: .infinity, alignment: .top)
        } else {
            ScrollViewReader { scroller in
            ScrollView(showsIndicators: false) { lines }
            // Keeps the newest message, then the dots under it, in view.
            .onChange(of: state.chatHistory.last?.id) { _, newest in
                guard newest != nil else { return }
                withAnimation(Motion.follow(reduceMotion)) { scroller.scrollTo(Self.foot, anchor: .bottom) }
            }
            .onChange(of: state.chatWaiting) { _, waiting in
                if waiting { withAnimation(Motion.follow(reduceMotion)) { scroller.scrollTo(Self.foot, anchor: .bottom) } }
            }
            // A reply growing as it streams: its newest words stay in view,
            // once a beat, as they land (`AssistantService.streamBeat`).
            .onChange(of: Self.streamedLength(state.chatHistory)) { _, length in
                if length != nil { scroller.scrollTo(Self.foot, anchor: .bottom) }
            }
            .onAppear { scroller.scrollTo(Self.foot, anchor: .bottom) }
            }
        }
    }

    /// The transcript's foot: what following the conversation scrolls to.
    static let foot = "foot"

    /// How long the reply streaming in is; nil once none is.
    nonisolated static func streamedLength(_ history: [ChatMessage]) -> Int? {
        history.last.flatMap { $0.isStreaming ? $0.content.count : nil }
    }

    @ViewBuilder
    private func message(_ msg: ChatMessage, at index: Int, last: Bool, rows: Bool) -> some View {
        let offered = state.chatHistory.indices.contains(index + 1) && state.chatHistory[index + 1].offer != nil
        if msg.role == .user, offered {
            // Its DO line quotes it.
            EmptyView()
        } else if msg.role == .user {
            HStack {
                Spacer(minLength: 120)
                Text(msg.content).font(.system(size: 12.5)).foregroundStyle(NotchInk.primary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .background(accent.opacity(0.22), in: UnevenRoundedRectangle(topLeadingRadius: 13, bottomLeadingRadius: 13,
                                                                              bottomTrailingRadius: 4, topTrailingRadius: 13))
            }
        } else if let offer = msg.offer {
            doLine(offer)
        } else {
            let question = state.chatHistory[..<index].last { $0.role == .user }?.content ?? ""
            VStack(alignment: .leading, spacing: 6) {
                Text(msg.content).font(.system(size: 12.5)).foregroundStyle(NotchInk.primary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if let notice = msg.notice {
                    Text(notice).font(.system(size: 10.5)).foregroundStyle(NotchInk.tertiary)
                }
                if !msg.isStreaming {
                    let shown = rows ? NotchChat.rows(about: msg.about, in: inbox.entries()) : (shown: [], all: 0)
                    if !shown.shown.isEmpty { inboxRows(shown.shown) }
                    let work = last && shown.shown.isEmpty ? self.work(msg, question: question) : nil
                    if let work { workRow(work, msg, question: question) }
                    footer(msg, copy: work == nil, inboxAll: !shown.shown.isEmpty)
                }
            }
        }
    }

    /// An answer about Luna: the Inbox's rows, each with its one button, the
    /// same call as everywhere and only from the click.
    private func inboxRows(_ entries: [InboxQueue.Entry]) -> some View {
        let now = Date()
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(entries) { e in
                NotchInboxRow(entry: e, deck: inbox, now: now)
                    .padding(.horizontal, 9)
                    .background(Color.white.opacity(0.07), in: .rect(cornerRadius: 9, style: .continuous))
            }
        }
    }

    /// What an answer can become: tickets it lists, and a session in the
    /// project it is about (a folder here, the direct build).
    private struct Work {
        var tickets: [String]
        var project: NotchChat.Project?
    }

    private func work(_ msg: ChatMessage, question: String) -> Work? {
        // Tickets from an answer go on the board: none offered with no machine to keep them.
        let suggestions = deck.ticketsOffered
        let tickets = suggestions ? NotchChat.tickets(from: msg.content) : []
        var project: NotchChat.Project?
        #if !APPSTORE
        project = deck.project(question: question, reply: msg.content).flatMap { $0.folderName == nil ? nil : $0 }
        #endif
        if tickets.isEmpty && project == nil { return nil }
        return Work(tickets: tickets, project: project)
    }

    @ViewBuilder
    private func workRow(_ work: Work, _ msg: ChatMessage, question: String) -> some View {
        if let proposal = deck.tickets, proposal.reply == msg.id {
            // Shown first: nothing is made until Keep.
            VStack(alignment: .leading, spacing: 5) {
                ForEach(proposal.titles, id: \.self) { title in
                    HStack(spacing: 7) {
                        Image(systemName: "square.dashed").font(.system(size: 10)).foregroundStyle(NotchInk.tertiary)
                        Text(title).font(.system(size: 11.5)).foregroundStyle(NotchInk.secondary).lineLimit(1)
                    }
                }
                HStack(spacing: 8) {
                    NotchButton(NotchChat.keepTickets(proposal.titles.count), kind: .primary) { deck.keepTickets() }
                    NotchButton("Not now") { deck.dropTickets() }
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 7)
            .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 9, style: .continuous))
        } else {
            HStack(spacing: 6) {
                if !work.tickets.isEmpty {
                    ChatAct(title: NotchChat.makeTickets(work.tickets.count), accent: accentText, wash: accent) {
                        deck.proposeTickets(reply: msg, question: question)
                    }
                }
                if let project = work.project {
                    ChatAct(title: "Ask a session in \(project.name) ↗") {
                        deck.askSession(in: project, question: question, reply: msg.content)
                    }
                    .help("Opens a new session's composer in \(project.name), with this. It starts when you send it.")
                }
                ChatAct(title: "Copy") { deck.copy(msg.content) }
            }
        }
    }

    /// Under every reply: who answered and how fast, what Private Cloud,
    /// Claude or Codex saw and why, another engine, Copy, the Inbox.
    private func footer(_ msg: ChatMessage, copy: Bool, inboxAll: Bool) -> some View {
        let engine = msg.engine ?? .onDevice
        let other = self.other ?? deck.other(than: engine)
        return HStack(spacing: 10) {
            Text(NotchChat.footer(engine: engine, seconds: msg.seconds, saw: msg.saw)).lineLimit(1)
            if let other {
                Button(NotchChat.askLabel(other)) { Task { await deck.retry(msg.id) } }
                    .buttonStyle(.plain).foregroundStyle(accentText)
                    .disabled(state.chatWaiting)
                    .help(other.isApple ? "Ask again on Apple's model" : "Ask \(other.displayName), with what this chat has in view")
            }
            if copy { Button("Copy") { deck.copy(msg.content) }.buttonStyle(.plain) }
            Spacer(minLength: 0)
            if inboxAll { Button("Open all in Inbox ›") { state.open(.inbox) }.buttonStyle(.plain) }
        }
        .font(.system(size: 10.5))
        .foregroundStyle(Color.white.opacity(0.45))
    }

    /// A message that is an action: Do hands it to Luna Actions, which still
    /// show before anything moves.
    private func doLine(_ offer: NotchChat.Offer) -> some View {
        let blue = BotState.working.hex
        return HStack(spacing: 8) {
            Text("DO").font(.system(size: 10.5, weight: .bold)).foregroundStyle(NotchInk.text(blue))
            Text("\u{201C}\(offer.words)\u{201D} · \(offer.phrase)").font(.system(size: 12)).foregroundStyle(NotchInk.primary)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Button { deck.show(offer) } label: {
                HStack(spacing: 4) { Text("Show me"); Text("⏎").opacity(0.6) }
                    .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(Color.black)
                    .padding(.horizontal, 9).frame(height: 20)
                    .background(Color(hex: blue), in: .capsule)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10).frame(height: 34)
        .background(Color(hex: blue).opacity(0.12), in: .rect(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color(hex: blue).opacity(0.4), lineWidth: 1))
    }

    // MARK: - The composer

    private func composer(compact: Bool) -> some View {
        let listening = ask.voice.isListening
        let chipLabel = NotchChat.chip(preference: state.assistantEngine, next: nextRoute.engine, compact: compact)
        // One layout that changes, so the field stays one view, the caret
        // in it, as the chat goes from fresh to a conversation.
        let layout = compact ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 7))
        return layout {
            ChatField(state: state, focused: $focused, listening: listening, still: still,
                      placeholder: compact ? "Reply…" : "Ask \(buddyName) anything…", buddyName: buddyName, send: send)
            if compact {
                ModeSwitch(mode: Binding(get: { state.chatMode }, set: { state.chatMode = $0 }))
                engineChip(chipLabel)
            } else {
                HStack(spacing: 5) {
                    ModeSwitch(mode: Binding(get: { state.chatMode }, set: { state.chatMode = $0 }))
                    engineChip(chipLabel)
                    Spacer(minLength: 0)
                    mic(listening: listening)
                    SendButton(state: state, accent: accent, send: send)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, compact ? 5 : 8)
        .background(Color.white.opacity(0.08), in: .rect(cornerRadius: 12, style: .continuous))
        // A click anywhere on the field's line puts the caret in it.
        .simultaneousGesture(SpatialTapGesture().onEnded { _ in focused = true })
    }

    private func engineChip(_ label: String) -> some View {
        ComposerChip(open: state.chatEngineMenu, help: "Who answers", padding: 8, action: {
            state.chatEngineMenu.toggle()
        }) {
            HStack(spacing: 5) {
                Image(systemName: nextRoute.engine?.symbol ?? "circle").font(.system(size: 10))
                Text(label)
            }
        }
        .onNotchBlack()
    }

    /// Who answers: the composer's list on black, each engine saying where
    /// your words go, with how it is paid for.
    private var engineMenu: some View {
        let list = engines ?? deck.engines(privateCloudSupported: AssistantPane.privateCloudSupported)
        let rows = list.map { e in
            PopoverListRow(id: e.id, title: e.title, detail: e.line, badge: e.badge.map { badge in PopoverBadge(text: badge.text, hex: badge.hex) })
        }
        return NotchPopoverSurface {
            PopoverList(title: nil, rows: rows, chosen: state.assistantEngine.rawValue, width: 420, foot: false,
                        onPick: { deck.pickEngine($0) })
        }
    }

    /// The mic: held, it is ⌃⌥A here; a click starts a take that the next
    /// click ends, or a minute (`AskVoice.latchedLongest`). As its keys do, it
    /// types what was said into the field (`AskController.micDown`), never sent until ↩.
    private func mic(listening: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: listening ? "mic.fill" : "mic").font(.system(size: 10, weight: .semibold))
            Text(state.actions.askShortcut.display).font(.system(size: 11.5))
        }
        .foregroundStyle(listening ? NotchInk.onTheme : Color.white.opacity(0.85))
        .padding(.horizontal, 8).frame(height: 24)
        .background(listening ? accent : Color.white.opacity(0.08), in: .rect(cornerRadius: 7, style: .continuous))
        .animation(Motion.select(reduceMotion), value: listening)
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in micPressed() }
            .onEnded { _ in micReleased() })
        .help("Hold, or click to start and click again to stop (a minute at most): what you say is typed here, sent on ↩. "
              + "Hold \(state.actions.askShortcut.display) here, or \(state.actions.talkShortcut.display) anywhere, to do the same.")
        .accessibilityElement()
        .accessibilityLabel(listening ? "Stop listening" : "Type by voice")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            if listening {
                ask.voiceUp()
            } else {
                ask.micDown()
                ask.latchTake()
            }
            micLatched = !listening
        }
    }

    private func micPressed() {
        // A drag reports every move: the press is its first.
        guard micPressedAt == nil else { return }
        micPressedAt = Date()
        // A latched take its minute ended: this click starts the next.
        if micLatched, !ask.voice.isListening { micLatched = false }
        guard !micLatched else { return }
        ask.micDown()
    }

    private func micReleased() {
        let held = micPressedAt.map { Date().timeIntervalSince($0) } ?? 0
        micPressedAt = nil
        switch Self.micRelease(heldFor: held, latched: micLatched) {
        case .keepListening:
            micLatched = true
            ask.latchTake()
        case .stop:
            micLatched = false
            ask.voiceUp()
        }
    }

    enum MicRelease: Equatable { case keepListening, stop }

    /// A press let go: a click (shorter than a take, `AskVoice.shortest`)
    /// leaves the mic listening; a hold, or the click after one, ends the take.
    nonisolated static func micRelease(heldFor seconds: TimeInterval, latched: Bool) -> MicRelease {
        latched || seconds >= AskVoice.shortest ? .stop : .keepListening
    }

    /// Nothing can answer: say why, and where to fix it, before anyone types.
    private func unavailable(_ reason: AssistantUnavailable) -> some View {
        HStack(spacing: 10) {
            Image(systemName: reason.action == .wait ? "hourglass" : "exclamationmark.circle")
                .font(.system(size: 11)).foregroundStyle(NotchInk.tertiary)
            Text(reason.message).font(.system(size: 11.5)).foregroundStyle(NotchInk.secondary)
                .lineLimit(1).minimumScaleFactor(0.9)
            Spacer(minLength: 0)
            switch reason.action {
            case .openSystemSettings:
                NotchButton("Open Settings…", opensWindow: true, action: AssistantPane.openAppleIntelligenceSettings)
            case .openAssistantSettings:
                NotchButton("Settings…", opensWindow: true) { state.openSettings(at: .assistant) }
            case .wait:
                EmptyView()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
        .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 12, style: .continuous))
    }

    /// Sends what is typed. The buddy thinks until the reply is in, and the
    /// field has the focus again when it is.
    private func send() {
        let question = drafts.chat.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !state.chatWaiting else { return }
        drafts.chat = ""
        state.chatEngineMenu = false
        Task {
            await deck.send(question)
            refocus()
        }
    }

    /// The caret back in the field. Set to what it already says, the focus
    /// does nothing, though the field may have lost it: let go first, and
    /// take it again on the next turn of the main actor.
    private func refocus() {
        focused = false
        Task { @MainActor in focused = true }
    }
}

/// The composer's field: its own view, so a key typed draws it alone, not
/// the chat with the Inbox's rows and the suggestions above it.
private struct ChatField: View {
    var state: IslandState
    var focused: FocusState<Bool>.Binding
    let listening: Bool
    let still: Bool
    let placeholder: String
    let buddyName: String
    let send: () -> Void
    @Environment(IslandDrafts.self) private var drafts
    @Environment(AskController.self) private var ask

    /// The wave in the field's line: its bars' own width, the line's height.
    static let waveHeight: CGFloat = 18
    static let waveWidth: CGFloat = VoiceWave.width

    var body: some View {
        @Bindable var drafts = drafts
        let prompt = state.chatMode == .do ? "Tell \(buddyName) what to do…" : placeholder
        if listening {
            // The take as it is heard, where the typing would be, beside the
            // voice's wave (Core Animation's: drawn only while it listens).
                let words = ask.listeningWords
            HStack(spacing: 10) {
                VoiceWave(level: ask.voice.level)
                    .frame(width: Self.waveWidth, height: Self.waveHeight)
                Group {
                    if words.settled.isEmpty && words.volatile.isEmpty {
                        Text("Listening…").foregroundStyle(NotchInk.tertiary)
                    } else {
                        Text(AskIslandView.heard(settled: words.settled, volatile: words.volatile))
                    }
                }
                .font(.system(size: 12.5)).lineLimit(1).truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if still {
            Text(drafts.chat.isEmpty ? prompt : drafts.chat)
                .font(.system(size: 12.5)).foregroundStyle(drafts.chat.isEmpty ? NotchInk.tertiary : NotchInk.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            TextField(prompt, text: $drafts.chat)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused(focused)
                .onSubmit(send)
                .frame(maxWidth: .infinity)
        }
    }
}

/// The fresh composer's send button, which reads the draft: its own view for
/// the same reason as the field.
private struct SendButton: View {
    var state: IslandState
    @Environment(IslandDrafts.self) private var drafts
    let accent: Color
    let send: () -> Void

    var body: some View {
        Button(action: send) {
            Image(systemName: "arrow.up").font(.system(size: 11, weight: .bold)).foregroundStyle(NotchInk.onTheme)
                .frame(width: 24, height: 24).background(accent, in: .circle)
        }
        .buttonStyle(.plain)
        .disabled(state.chatWaiting || drafts.chat.trimmingCharacters(in: .whitespaces).isEmpty)
        .accessibilityLabel("Send")
    }
}

/// One of a fresh chat's suggestions: its glyph in the colour of what it is
/// about, the question, and the key that sends it.
private struct SuggestionRow: View {
    let suggestion: NotchChat.Suggestion
    let key: Int
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: suggestion.symbol).font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(suggestion.hex.map(NotchInk.text) ?? NotchInk.secondary)
                    .frame(width: 14)
                Text(suggestion.text).font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.8)).lineLimit(1)
                Spacer(minLength: 8)
                NotchKeycap("\(key)")
            }
            .padding(.horizontal, 8).frame(height: 25)
            .background(Color.white.opacity(hovered ? 0.06 : 0), in: .rect(cornerRadius: 8, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help("Ask this (\(key))")
    }
}

/// Ask | Do, on the composer: the chat answers, or the words go to Luna Actions.
private struct ModeSwitch: View {
    @Binding var mode: NotchChat.Mode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var fill

    var body: some View {
        HStack(spacing: 0) {
            ForEach(NotchChat.Mode.allCases, id: \.self) { m in
                Button { mode = m } label: {
                    Text(m.label).font(.system(size: 11, weight: mode == m ? .semibold : .regular))
                        .foregroundStyle(mode == m ? NotchInk.primary : Color.white.opacity(0.6))
                        .padding(.horizontal, 9).frame(height: 20)
                        .background {
                            if mode == m {
                                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.white.opacity(0.16))
                                    .matchedGeometryEffect(id: "on", in: fill)
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(m == .ask ? "Ask: the chat answers, and an action waits for Show me"
                                : "Do: the words go to Luna Actions, which show before they move anything")
            }
        }
        .padding(2)
        .background(Color.white.opacity(0.08), in: .rect(cornerRadius: 7, style: .continuous))
        .animation(Motion.select(reduceMotion), value: mode)
    }
}

/// A small action under a reply: "+ Make 2 tickets in Intake", "Copy".
private struct ChatAct: View {
    let title: String
    var accent: Color? = nil
    /// The buddy's wash, for the one that makes something.
    var wash: Color? = nil
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 10.5, weight: .semibold)).lineLimit(1)
                .foregroundStyle(wash != nil ? (accent ?? NotchInk.primary) : NotchInk.primary)
                .padding(.horizontal, 9).frame(height: 19)
                .background(wash.map { $0.opacity(hovered ? 0.4 : 0.3) } ?? Color.white.opacity(hovered ? 0.16 : 0.10), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .fixedSize()
    }
}

/// Three dots swelling in turn while a reply is awaited. Core Animation runs
/// them (`LoopLayer`): as a SwiftUI `repeatForever` the loop was worked out
/// in-process on every refresh for as long as the answer took. The dots here
/// are what a snapshot shows, at rest.
struct TypingDotsView: View {
    var color: Color = Color(hex: "#6E7276")
    @State private var live = false

    var body: some View {
        HStack(spacing: LoopLayerView.dotSpacing) {
            ForEach(0..<3, id: \.self) { _ in
                Circle()
                    .fill(color)
                    .frame(width: LoopLayerView.dotSize, height: LoopLayerView.dotSize)
                    .scaleEffect(LoopLayerView.dotScale.rest)
            }
        }
        .padding(.horizontal, LoopLayerView.dotInset.width).padding(.vertical, LoopLayerView.dotInset.height)
        .opacity(live ? 0 : 1)
        // Over the still dots, so it is exactly their size.
        .overlay { LoopLayer(loop: .dots(NSColor(color)), live: $live).opacity(live ? 1 : 0) }
    }
}
