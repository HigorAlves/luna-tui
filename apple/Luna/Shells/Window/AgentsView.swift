import SwiftUI
import LunaDesign
import AppKit
import BuddyEngine

/// Luna's window: Board (the machine's tickets in its eight stages, Today and
/// the Inbox), Sessions, Git (your pull requests by what they need from you),
/// Jira (your issues and the tickets carrying them) and Machine (what it
/// runs), each with an inspector beside it. All five are always there: with no
/// machine set up the machine's say "Connect a Harness".
struct AgentsView: View {
    /// The Labs flags (Session tools); a test's own.
    var flags: FeatureFlags = .shared
    /// Reads the commands and skills the user has, for the composer; a test's own reads none.
    var refreshCatalog: @MainActor (AgentSessionStore, URL?) -> Void = { $0.refreshCatalog(project: $1) }
    /// Told each mode as it shows.
    var onMode: @MainActor (Mode) -> Void = { _ in }
    @Environment(AgentSessionStore.self) var store
    @State var selected: String?
    /// A page in place of a session (Labs: Session tools): Previous, outside sessions, search.
    @State var page: SessionsPage?
    /// Save as Markdown's sheet, for this session (Labs: Session tools).
    @State var exporting: UUID?
    /// The sidebar's field searches every session's words (Labs: Session tools).
    @State var everything = false
    @State var searchModel = SessionSearchModel()
    /// Sessions started outside Luna, read when their page or search shows.
    @Environment(OutsideSessionsReader.self) var outside
    @State var query = ""
    @State var draft = ""
    /// The boost picked for the next message (Labs: Session tools): its line follows the words, once.
    @State var boost: Boost?
    /// What was typed in each session (Labs: Session tools), and the row whose draft the composer holds.
    @State var drafts = SessionDrafts()
    @State var draftRow: String?
    /// Drafts put aside with ⌘S, per session, in memory (Labs: Session tools).
    @State var stash = DraftStash()
    /// How much of each session's thread shows (Labs: Session tools), in memory.
    @State var details: [UUID: ThreadDetail.Level] = [:]
    @State var newKind: AgentKind = .claudeCode
    @State var newFolder: URL?
    /// The hero's model, effort and mode: the new session starts with them.
    @State var newModel: String?
    /// The new session's engine choice; nil = its CLI's sign-in.
    @State var newEngine: HarnessChoice?
    /// The hero's Compare with (Labs: Session tools).
    @State var compareWith: AgentKind?
    /// The hero's Coordinator (Labs: Session tools).
    @State var newCoordinator = false
    /// Tickets whose bind chip was taken off the draft (`StartWork`).
    @State var unbound: Set<UUID> = []
    @State var newEffort: String?
    @State var newMode: String?
    @State var newSaver = TokenSaver.savedDefaults()
    @State var attachments: [URL] = []
    /// What `@` picked into the draft: tickets, pull requests, issues, threads (`SessionMentions`).
    @State var mentions: [SessionMention] = []
    /// Where the session opened on stood when it was opened: the first turn that ended unseen.
    @State var awayFrom: UUID? = nil
    /// Where the thread scrolls when a session opens: the end, or the first unseen prompt.
    @State var jumpTo: String = "end"
    /// Sent messages' Jump: the prompt the thread brings into view.
    @State var reveal: ThreadReveal?
    /// The subagent whose own conversation shows in place of the thread (Labs: Session tools).
    @State var subagentOpen: String?
    @State var inspector = false
    /// The inspector column's width, dragged at its leading edge.
    @State var inspectorWidth = AgentsView.inspectorWidth.ideal
    /// The detail's width, thread and inspector together: the inspector fits in it.
    @State var detailWidth: CGFloat = 0
    @State var wave: PreviewCommand? = nil
    @State var inspectorSelection = InspectorSelection()
    /// The session whose name is being edited in its top bar.
    @State var renaming: UUID?
    /// The sidebar row whose name is being edited in place.
    @State var renamingRow: String?
    /// "Renamed to …" with its Undo, for a moment.
    @State var renameToast: (id: UUID, title: String, undo: AgentSessionStore.RenameUndo?)?
    @State var error: String?
    /// The alert's title: a session that did not start, or a message that did not go.
    @State var errorTitle = "Could not start"
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    enum Mode: String, CaseIterable { case sessions, board, inbox, git, jira, machine }
    @State var mode: Mode = .board
    @Environment(BoardStore.self) var boardStore
    @Environment(RunController.self) var runs
    /// A test's own; the window's by default.
    @State var nav = BoardNavigator.shared
    @State var boardTask: UUID?
    @State var boardQuery = ""
    @State var boardFilter = BoardLogic.Filter()
    @Environment(GitStore.self) var git
    @Environment(GitActions.self) var gitActions
    @Environment(InboxNeeds.self) var needs
    @Environment(AgentCatalog.self) var catalog
    @Environment(ReadAloud.self) var readAloud
    @Environment(IslandState.self) var island
    @Environment(SessionGitContext.self) var sessionContext
    /// Bumped by `/` in Git's list: its sidebar's search takes the cursor.
    @State var gitSearchAsks = 0
    /// Git's confirmation up: merge, close, or a clone before an agent.
    @State var gitSheet: GitSheet?
    @Environment(JiraWindow.self) var jiraWindow
    @Environment(JiraStore.self) var jira

    /// The sidebar, shown or hidden (⌃⌘S, or the button beside the traffic lights).
    @State var keyRouter = KeyRouter()
    @State var columns: NavigationSplitViewVisibility = .all
    /// Where the traffic lights are, for the mode switch under them.
    @State var lights: TrafficLightsMetrics?

    static let minSize = CGSize(width: 1100, height: 680)
    /// What the window opens at before the user sizes it; the board's seven open stages and Done's rail fit beside the sidebar.
    static let openSize = CGSize(width: 1440, height: 860)
    static let sidebarWidth: (min: CGFloat, ideal: CGFloat, max: CGFloat) = (220, 260, 380)

    /// Luna's window as `openAgents` shows it: a hosting controller (the split view bridges its toolbar through
    /// it), a hidden toolbar, the minimum and opening sizes.
    static func makeWindow() -> NSWindow {
        // A hosting controller, not a bare hosting view: the split view
        // bridges its toolbar through the controller. A toolbar must already
        // exist, else installing one mid-layout throws; it is kept hidden.
        let hosting = NSHostingController(rootView: AgentsView().lunaEnvironment())
        // SwiftUI must not push the split view's min and max sizes into the
        // window's constraints: it does so mid-layout and AppKit throws.
        hosting.sizingOptions = []
        let win = NSWindow(contentViewController: hosting)
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        win.contentMinSize = AgentsView.minSize
        // Named for the Window menu and accessibility, never drawn: the top of
        // the window is the sidebar (the traffic lights over it) and each
        // mode's own 56 pt band, as in the session study. No title row.
        win.title = "Luna"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        // SwiftUI still wants a toolbar to install into (the split view asks
        // for one, and installing it mid-layout throws), but it is never
        // shown: its row would sit above the bands and push them down.
        let toolbar = NSToolbar(identifier: "LunaAgents")
        toolbar.isVisible = false
        toolbar.allowsUserCustomization = false
        win.toolbar = toolbar
        win.setContentSize(AgentsView.openSize)
        return win
    }

    /// The mode the window opens on: Git when it was asked for (it was asked
    /// last, since anything asking for the board after clears it), the board
    /// for a ticket, a ritual or Today, else the mode it had.
    /// Jira and the Inbox the same way: whichever was asked last, since each ask clears the others'.
    nonisolated static func openingMode(_ current: Mode, board: Bool, git: Bool, jira: Bool = false, machine: Bool = false, inbox: Bool = false) -> Mode {
        machine ? .machine : jira ? .jira : git ? .git : inbox ? .inbox : board ? .board : current
    }

    /// The mode switch: Board · Inbox · Sessions · Git · Jira · Machine as glyphs, the Inbox
    /// with the count of what needs you and Git with the count of pull requests that need you.
    /// With no machine set up, the Board, Inbox, Git, Jira and Machine say "Connect a Harness".
    nonisolated static func modes(gitBadge: Int, inboxBadge: Int = 0) -> [WindowModeItem] {
        Mode.ordered.map { mode in
            if mode == .git, gitBadge > 0 {
                return WindowModeItem(mode: mode, badge: gitBadge, said: gitBadge == 1 ? "1 pull request needs you" : "\(gitBadge) pull requests need you")
            }
            if mode == .inbox, inboxBadge > 0 { return WindowModeItem(mode: mode, badge: inboxBadge, said: "\(inboxBadge) need you") }
            return WindowModeItem(mode: mode)
        }
    }

    /// The terminal view: Session tools on, the direct build (the sandbox can't start a CLI).
    @MainActor static var terminalOffered: Bool {
        #if APPSTORE
        false
        #else
        FeatureFlags.shared.isOn(.sessionsPro)  // static: no instance to hold the flags
        #endif
    }
    /// A card's properties, its runs and a diff read without scrolling sideways.
    nonisolated static let inspectorWidth: (min: CGFloat, ideal: CGFloat, max: CGFloat) = (360, 460, 720)

    /// "4% of 1M context", or the tokens alone before the window is known.
    nonisolated static func contextLine(used: Int?, window: Int?) -> String? {
        guard let used else { return nil }
        func short(_ n: Int) -> String { n >= 1_000_000 ? "\(n / 1_000_000)M" : n >= 1_000 ? "\(n / 1_000)K" : "\(n)" }
        guard let window, window > 0 else { return "\(short(used)) tokens" }
        return "\(Int((Double(used) * 100 / Double(window)).rounded()))% of \(short(window)) context"
    }

    /// The header's second line: "luna-notch · fix/hook-state · PR #29".
    nonisolated static func place(folder: String, branch: String?, pullRequest: Int?) -> String {
        [folder, branch, pullRequest.map { "PR #\($0)" }].compactMap { $0 }.joined(separator: " · ")
    }

    /// How full the context is, 0…1, once the window is known.
    nonisolated static func contextFraction(used: Int?, window: Int?) -> Double? {
        guard let used, let window, window > 0 else { return nil }
        return min(1, Double(used) / Double(window))
    }

    /// A failed turn is no dead end: the next message starts a turn again.
    nonisolated static func canSend(draft: String, status: AgentStatus) -> Bool {
        let open = switch status {
        case .idle, .working, .approval, .question, .failed: true
        case .starting, .ended: false
        }
        return open && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }


    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            VStack(spacing: 0) {
                // Under the traffic lights, which sit at the top of the sidebar.
                WindowModeSwitch(modes: Self.modes(gitBadge: git.needsYou, inboxBadge: needs.snapshot.count), selection: $mode)
                    .padding(.horizontal, 10).padding(.top, WindowModeSwitch.top(lights: lights)).padding(.bottom, 8)
                if mode == .machine {
                    MachineSidebar()
                } else if mode == .jira {
                    jiraSidebar
                } else if mode == .git {
                    gitSidebar
                } else if mode == .board || mode == .inbox {
                    boardSidebar
                } else {
                    sessionsSidebar
                }
            }
            .animation(Motion.fade(reduceMotion), value: mode)
            // The switch is placed from the window's top by the lights, not below the hidden toolbar's safe area.
            .ignoresSafeArea(.container, edges: .top)
            .background { TrafficLightsReader { lights = $0 }.frame(width: 0, height: 0) }
            // As the detail's: a sidebar asked for no width is measured at none, and its wrapped text is as tall as it gets.
            .frame(minWidth: Self.sidebarWidth.min)
            .background(SidebarGround())
            // No toolbar: the button beside the traffic lights, or ⌃⌘S (the hidden button below), shows and hides the sidebar.
            .toolbar(removing: .sidebarToggle)
            // Wide enough for a folder, a branch and a title on first open.
            .navigationSplitViewColumnWidth(min: Self.sidebarWidth.min, ideal: Self.sidebarWidth.ideal, max: Self.sidebarWidth.max)
        } detail: {
            // The inspector is a column of our own, not `.inspector`: on macOS
            // that column is placed through the window's toolbar, which this
            // window keeps hidden (its top is each mode's band), and it opened
            // past the window's right edge.
            HStack(spacing: 0) {
            VStack(spacing: 0) {
                if mode == .machine {
                    MachineModeView().transition(.opacity)
                } else if mode == .jira {
                    jiraDetail
                } else if mode == .git {
                    gitDetail
                } else if mode == .inbox || mode == .board {
                    boardDetail
                } else {
                    sessionsDetail
                }
            }
            // One mode or session gives way to the next; nothing cuts.
            .animation(Motion.fade(reduceMotion), value: mode)
            .animation(Motion.fade(reduceMotion), value: selected)
            .animation(Motion.fade(reduceMotion), value: page)
            .animation(Motion.fade(reduceMotion), value: nav.pageTask)
            // Short of room the thread gives way, never pushing the inspector past
            // the window's right edge; what doesn't fit runs under the inspector,
            // which is opaque and drawn after it. Never clipped here: a clip
            // would stop at the safe area and cut the band off under the title bar.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            // The band at the top of every mode is the window's top bar: it
            // runs up under the (transparent, toolbar-less) title bar.
            .ignoresSafeArea(edges: .top)
            .background(SettingsTheme.page)
            .background { shortcuts }
            if mode == .machine {
                MachineModeInspector()
            } else if mode == .jira {
                jiraInspector
            } else if mode == .git {
                gitInspector
            } else if inspector {
                InspectorColumn(width: $inspectorWidth, available: detailWidth) { inspectorContent }
                    // A slide only: an opacity on the column would wrap every tab's own fade.
                    .transition(.move(edge: .trailing))
            }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { detailWidth = $0 }
            // The detail asks for what the window gives it at the least. Asked for nothing, a card's wrapped text is
            // measured at no width, a line a letter, and the window grows to that height whenever it is on screen.
            .frame(minWidth: Self.minSize.width - Self.sidebarWidth.max)
            .animation(Motion.select(reduceMotion), value: inspector)
            .animation(Motion.select(reduceMotion), value: git.pick == nil)
            .animation(Motion.select(reduceMotion), value: jiraPick == nil)
        }
        .environment(inspectorSelection)
        .modifier(SidebarButton(isShown: columns != .detailOnly, action: toggleSidebar))
        .overlay(alignment: .bottom) {
            if let toast = renameToast {
                RenameToast(title: toast.title, onUndo: toast.undo.map { undo in {
                    store.undo(undo)
                    withAnimation(Motion.fade(reduceMotion)) { renameToast = nil }
                } })
                .padding(.bottom, 24)
                .transition(.opacity)
            }
        }
        // The window's one set of keys: the mode's and its inspector's surfaces hear by turns.
        .keyRoot(keyRouter)
        // The key help's ⌘1–⌘6 rows switch here too.
        .onAppear { keyRouter.switchMode = { mode = $0 } }
        // Every stock control in the buddy's accent, as in Settings.
        .tint(SettingsTheme.accent)
        .onAppear {
            refreshCatalog(store, newFolder)
            // The board's pickers offer what the installed Claude Code does.
            catalog.probeIfNeeded()
            // A window closed when Git or a ticket was asked for is built
            // afresh, on the board: what was asked is read here, not only on change.
            mode = Self.openingMode(mode, board: nav.openTask != nil || nav.ritual != nil || nav.band != .board, git: nav.takeGit(),
                                    jira: nav.takeJira(), machine: nav.takeMachine(), inbox: nav.takeInbox())
            if mode == .jira { jiraWindow.open() }
            if let s = nav.takeSession() { mode = .sessions; selected = s }
            takeCompose()
        }
        .onChange(of: newFolder) { _, f in refreshCatalog(store, f) }
        .onChange(of: mode, initial: true) { _, m in onMode(m) }
        .onChange(of: query) { _, q in searchShows(q) }
        .onChange(of: everything) { _, _ in searchShows(query) }
        .onChange(of: nav.asks) { _, _ in mode = .board }
        // The notch's Open session: Sessions, on the session that asks.
        .onChange(of: nav.sessionAsks) { _, _ in if let s = nav.takeSession() { mode = .sessions; selected = s } }
        // The notch chat's Ask a session: a new session in that folder, the words in its composer, not sent.
        .onChange(of: nav.composeAsks) { _, _ in takeCompose() }
        .onChange(of: nav.gitAsks) { _, _ in if nav.takeGit() { mode = .git } }
        .onChange(of: nav.jiraAsks) { _, _ in if nav.takeJira() { mode = .jira } }
        .onChange(of: mode) { _, m in if m == .jira { jiraWindow.open() } }
        .onChange(of: nav.machineAsks) { _, _ in if nav.takeMachine() { mode = .machine } }
        .onChange(of: nav.inboxAsks) { _, _ in if nav.takeInbox() { mode = .inbox } }
        // A card picked opens the side panel; nothing picked closes it.
        .onChange(of: boardTask) { _, t in if mode == .board || mode == .inbox { inspector = t != nil } }
        // A plan card's Open in Docs: the inspector comes to read it.
        .onChange(of: inspectorSelection.doc) { _, d in if d != nil { inspector = true } }
        .onChange(of: boardQuery) { _, q in boardFilter.query = q }
        .onChange(of: boardFilter.query) { _, q in if q != boardQuery { boardQuery = q } }
        // Apple Intelligence's question at Start, wherever Start was pressed in the window.
        .sheet(item: Binding(get: { runs.appleQuestion }, set: { if $0 == nil { runs.clearGateQuestion() } })) { q in
            AppleStartSheet(question: q, onAnyway: { runs.answerGateQuestion(anyway: true) }, onOffer: { runs.answerGateQuestion(anyway: false) })
        }
        .sheet(item: Binding(get: { exporting.flatMap { id in store.sessions.first { $0.id == id } } },
                             set: { if $0 == nil { exporting = nil } })) { session in
            ExportSheet(session: session, onDone: { exporting = nil })
        }
        .sheet(item: $gitSheet) { gitSheetContent($0) }
        // Read in the background (Labs: Session tools, off by default): told of turns ending, says nothing unless set.
        .onAppear { if flags.isOn(.sessionsPro) { readAloud.follow(store) } }
        .onChange(of: selected) { _, new in
            store.viewing = viewing; inspectorSelection.doc = nil; showDraft(for: new); if new != nil { page = nil }
            subagentOpen = nil
        }
        .onChange(of: mode) { _, _ in store.viewing = viewing }
        .onDisappear { store.viewing = nil; jiraWindow.close() }
        .onChange(of: selected) { _, id in
            guard let id, let uuid = UUID(uuidString: id) else { jumpTo = "end"; return }
            // Unseen turn: land on its prompt, not past it. Seen: the end.
            awayFrom = store.sessions.first { $0.id == uuid }?.unseenFrom
            if let s = store.sessions.first(where: { $0.id == uuid }), s.unread,
               let prompt = s.messages.last(where: { $0.role == .user }) {
                // With the away summary, land where it starts: every turn that ended unseen.
                jumpTo = (flags.isOn(.sessionsPro) ? s.unseenFrom : nil)?.uuidString ?? prompt.id.uuidString
            } else { jumpTo = "end" }
            store.markRead(uuid)
        }
        .alert(errorTitle, isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }



    /// What the inspector column holds for the mode and selection.
    @ViewBuilder var inspectorContent: some View {
        if mode == .board || mode == .inbox { boardInspector } else { sessionsInspector }
    }

    /// The window has no toolbar, so its two keys live here: ⌃⌘S for the
    /// sidebar, ⌘⇧I for the inspector (whose button ends every band).
    func toggleSidebar() {
        withAnimation(Motion.select(reduceMotion)) { columns = columns == .detailOnly ? .all : .detailOnly }
    }

    var shortcuts: some View {
        ZStack {
            Button("Show or hide the sidebar") { toggleSidebar() }
            .keyboardShortcut("s", modifiers: [.control, .command])
            Button("Show or hide the inspector") { inspector.toggle() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            // Plan the day from anywhere in the window: the board, a task's page, Sessions.
            Button("Plan the day") { nav.start(.planning) }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            // ⌘1–⌘6: the modes, in the switch's order, as Xcode's navigators (the key help lists them, `WindowModeKeys`).
            ForEach(Mode.ordered, id: \.self) { m in
                Button(m.name) { mode = m }.keyboardShortcut(KeyEquivalent(Character(String(m.key))), modifiers: .command)
            }
        }
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }




    /// A card's run opens in Sessions.
    func openSession(_ id: UUID) {
        mode = .sessions
        selected = id.uuidString
    }






}

/// The window's top bar, at the top of the detail column in every mode: 56 pt,
/// its pieces 12 apart, a hairline under it. The window has no toolbar and a
/// transparent title bar, so this band is where the window is dragged from.
struct WindowBand<Content: View, Trailing: View>: View {
    @ViewBuilder let content: () -> Content
    /// The band's end (⋯, the inspector's toggle): always drawn whole. Short
    /// of room the rest gives way and clips, never this.
    @ViewBuilder var trailing: () -> Trailing
    /// Past the traffic lights and the sidebar button while the sidebar is hidden.
    @Environment(\.bandLeadingInset) private var leadingInset

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) { content() }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .clipped()
            trailing()
        }
            .padding(.leading, 16 + leadingInset).padding(.trailing, 16)
            .frame(maxWidth: .infinity, minHeight: WindowChrome.bandHeight, maxHeight: WindowChrome.bandHeight)
            .background { WindowDragArea() }
            .overlay(alignment: .bottom) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
            // Opaque and in front: a scroll view below draws past its own top
            // toward the window's edge (macOS 26 resolves the safe area into
            // its margins), which put the thread over the header and took
            // the header's clicks.
            .background(SettingsTheme.page)
            .zIndex(1)
    }
}

extension WindowBand where Trailing == EmptyView {
    init(@ViewBuilder content: @escaping () -> Content) {
        self.init(content: content, trailing: { EmptyView() })
    }
}

/// A session's name edited in place, as the study's "Rename a session"
/// draws it: the text starts selected to type over, Claude Code's own name
/// one click away, ↩ saves, esc cancels; nothing is saved until ↩ (clicking
/// away leaves it). `compact`: a sidebar row's, the field alone.
struct SessionTitleField: View {
    let title: String
    /// Claude Code's name for it, offered when it differs.
    var suggestion: String? = nil
    var compact = false
    var size: CGFloat = 13
    /// The name to keep (empty brings the auto name back), or nil when left.
    let onDone: (String?) -> Void
    @State private var draft: String
    @State private var done = false
    @FocusState private var focused: Bool

    init(title: String, suggestion: String? = nil, compact: Bool = false, size: CGFloat = 13, onDone: @escaping (String?) -> Void) {
        self.title = title; self.suggestion = suggestion; self.compact = compact; self.size = size; self.onDone = onDone
        _draft = State(initialValue: title)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            TextField("Session name", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: size, weight: .semibold))
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(.background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(SettingsTheme.accent, lineWidth: 2))
                .focused($focused)
                .onSubmit { finish(draft) }
                .onKeyPress(.escape) { finish(nil); return .handled }
                .onChange(of: draft) { _, now in if now.count > SessionName.limit { draft = String(now.prefix(SessionName.limit)) } }
                .accessibilityLabel("Session name")
            if !compact {
                HStack(spacing: 6) {
                    InspectorKeycap(keys: "↩"); Text("Save")
                    InspectorKeycap(keys: "esc"); Text("Cancel")
                    if let suggestion, suggestion != draft {
                        Button { draft = suggestion; focused = true } label: {
                            Label("Suggest: \(suggestion)", systemImage: "sparkles").lineLimit(1)
                        }
                        .buttonStyle(InspectorButtonStyle(tone: .tinted, height: 18, size: 10.5))
                        .help("Claude Code's name for it")
                    }
                    Spacer(minLength: 4)
                    Text("\(draft.count) / \(SessionName.limit)").monospacedDigit()
                }
                .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .onAppear {
            focused = true
            // The text starts selected, to type over.
            Task { @MainActor in NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }
        }
        .onChange(of: focused) { _, now in
            guard !now else { return }
            // Clicking away leaves it; a click on Suggest gives the focus straight back.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                if !focused { finish(nil) }
            }
        }
    }

    /// Once: ↩, esc and the focus leaving can all arrive for one edit.
    private func finish(_ name: String?) {
        guard !done else { return }
        done = true
        onDone(name == title ? nil : name)
    }
}

/// A session's name in its top bar: on hover a wash and a pencil, a click edits it.
struct SessionTitleLabel: View {
    let title: String
    let onEdit: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onEdit) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(hovering ? Color.primary.opacity(0.045) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                Image(systemName: "pencil").font(.system(size: 11)).foregroundStyle(.secondary).opacity(hovering ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.leading, -7)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Rename")
        .accessibilityLabel("\(title), rename")
    }
}

/// "Renamed to “…”", with Undo (⌘Z) for a moment.
struct RenameToast: View {
    let title: String
    let onUndo: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(InspectorInk.state(.finished))
            Text("Renamed to “\(title)”").lineLimit(1)
            if let onUndo {
                Button(action: onUndo) { HStack(spacing: 4) { Text("Undo"); Text("⌘Z").opacity(0.7) } }
                    .buttonStyle(InspectorButtonStyle(tone: .grey, height: 24, size: 11.5, ink: InspectorInk.terminalText))
                    .keyboardShortcut("z", modifiers: .command)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(InspectorInk.terminalText)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(InspectorInk.terminal, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 11, y: 8)
    }
}

/// The empty part of a band: dragging it moves the window, as a title bar would.
struct WindowDragArea: View {
    var body: some View {
        Color.clear.contentShape(.rect)
            .gesture(WindowDragGesture())
            .allowsWindowActivationEvents(true)
    }
}

/// Shows or hides the inspector; the last thing in every band. Tinted with
/// the accent while the inspector is open.
struct InspectorToggle: View {
    @Binding var isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button { isOn.toggle() } label: {
            Image(systemName: "sidebar.trailing").font(.system(size: 14))
                .foregroundStyle(isOn ? SettingsTheme.accent : Color.secondary)
                .frame(width: 28, height: 26)
                .background(isOn ? SettingsTheme.accent.opacity(0.12) : .clear, in: .rect(cornerRadius: 7, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .animation(Motion.press(reduceMotion), value: isOn)
        .help("Show or hide the inspector (⌘⇧I)")
        .accessibilityLabel("Inspector")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A state as a pill: a dot (or a glyph) in the state's colour, its name in a
/// darker shade of it, on the colour at 16 %.
struct StatusPill: View {
    let label: String
    let hex: String
    var symbol: String? = nil

    /// The label's ink: the state's colour taken towards black on a light page,
    /// towards white on a dark one, so it reads on its own wash.
    nonisolated static func ink(hex: String, dark: Bool) -> RGB {
        RGB(hex: hex).mix(dark ? .white : .black, dark ? 0.35 : 0.42)
    }

    /// `ink` for whichever page the view is on.
    static func shade(_ hex: String) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let c = ink(hex: hex, dark: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
            return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
        })
    }

    var body: some View {
        let ink = Self.shade(hex)
        HStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).foregroundStyle(Color(hex: hex))
            } else {
                Circle().fill(Color(hex: hex)).frame(width: 7, height: 7)
            }
            // No words: the dot alone, as a narrow bar draws it.
            if !label.isEmpty { Text(label).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(ink).lineLimit(1) }
        }
        .padding(.horizontal, label.isEmpty ? 8 : 10)
        .frame(height: 24)
        .background(Color(hex: hex).opacity(0.16), in: Capsule())
        .fixedSize()
    }
}

/// A session's top bar: the buddy, the title over where it works; then the
/// status, how full the context is, the ticket, ⋯ (Fork, the pull request,
/// Save as task) and the inspector's toggle. The cost and the context's
/// numbers are the inspector's Session.
struct SessionHeader: View {
    @Environment(IslandState.self) private var island
    let session: AgentSession
    let branch: String?
    /// The ticket this session runs for: its id on the board, and its title.
    let ticket: (id: String, title: String)?
    @Binding var inspector: Bool
    /// The title is being edited in place: ↩ keeps it, esc leaves it.
    var renaming: Binding<Bool> = .constant(false)
    /// The name kept (empty brings the auto name back).
    var onRename: (String) -> Void = { _ in }
    var onTicket: () -> Void = {}
    var onFork: () -> Void = {}
    var onSaveAsTask: () -> Void = {}
    /// A session can become a ticket.
    var canSaveAsTask: Bool = true
    /// Compact now (Labs: Session tools): `/compact` to the session; nil hides it.
    var onCompact: (() -> Void)? = nil
    /// Save as Markdown…, Copy as Markdown, Open in a new window (Labs: Session tools); nil hides them.
    struct Export {
        var save: () -> Void
        var copy: () -> Void
        var window: () -> Void
    }
    var export: Export? = nil
    /// Close when it finishes (Labs: Session tools): armed, it closes to Previous once a turn ends idle; nil hides it.
    var closeWhenDone: Binding<Bool>? = nil
    /// The branches of this conversation (Edit and resend), oldest first, and the switch between them.
    var branches: [UUID] = []
    var onBranch: (UUID) -> Void = { _ in }
    /// Ask a side question… (Labs: Session tools): `/btw ` in the composer; nil hides it.
    var onSideQuestion: (() -> Void)? = nil
    /// Open in terminal view (Labs: Session tools, direct build): why it can't now, and the click; nil hides it.
    struct Terminal {
        var refusal: String?
        var open: () -> Void
    }
    var terminal: Terminal? = nil
    @State private var contextOpen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// "Limited until 3:40 PM", or "Limited" before the reset is known.
    nonisolated static func limitLabel(until: Date?) -> String {
        until.map { "Limited until \($0.formatted(date: .omitted, time: .shortened))" } ?? "Limited"
    }

    var body: some View {
        let pr = session.linkedPullRequest
        let prNumber = pr.flatMap { ComposerGit.pullRequestNumber(from: $0.absoluteString) }
        WindowBand {
            BuddyPreviewView(buddy: island.buddySettings.buddy, state: session.status.botState)
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                if renaming.wrappedValue {
                    SessionTitleField(title: session.title, suggestion: session.autoTitle, onDone: { name in
                        if let name { onRename(name) }
                        renaming.wrappedValue = false
                    })
                } else {
                    SessionTitleLabel(title: session.title) { renaming.wrappedValue = true }
                    place(pr: pr, number: prNumber)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            if session.limited {
                StatusPill(label: Self.limitLabel(until: session.limitedUntil), hex: BotState.ratelimit.hex, symbol: "hourglass")
                    .help("The account hit its usage limit")
            }
            // Short of room: "Plan ready · waiting on you", then "Plan ready", then its dot alone.
            let status = session.pendingApproval?.kind == .plan ? "Plan ready · waiting on you" : session.statusLabel
            ViewThatFits(in: .horizontal) {
                StatusPill(label: status, hex: session.status.hex)
                StatusPill(label: session.statusLabel, hex: session.status.hex)
                StatusPill(label: "", hex: session.status.hex)
            }
            .help(status)
            .accessibilityLabel(status)
            .layoutPriority(1)
            .animation(Motion.fade(reduceMotion), value: session.status)
            if branches.count > 1, let at = branches.firstIndex(of: session.id) {
                HStack(spacing: 2) {
                    Button { onBranch(branches[at - 1]) } label: { Image(systemName: "chevron.left").frame(width: 18, height: 22).contentShape(.rect) }
                        .buttonStyle(.plain).disabled(at == 0).help("The earlier branch")
                    Text("\(at + 1) of \(branches.count)").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).monospacedDigit()
                    Button { onBranch(branches[at + 1]) } label: { Image(systemName: "chevron.right").frame(width: 18, height: 22).contentShape(.rect) }
                        .buttonStyle(.plain).disabled(at == branches.count - 1).help("The later branch")
                }
                .font(.system(size: 10, weight: .semibold))
                .help("Branches of this conversation, from Edit and resend")
            }
            if let fraction = AgentsView.contextFraction(used: session.contextUsed, window: session.contextWindow) {
                if let onCompact {
                    // The meter as a button: how full the context is, amber from 80 %, and Compact now.
                    Button { contextOpen.toggle() } label: {
                        HStack(spacing: 5) {
                            WindowContextRing(fraction: fraction, compacting: session.compacting)
                            if fraction >= ContextMeter.warnAt {
                                Text("\(Int((fraction * 100).rounded()))%").font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(InspectorInk.approval).monospacedDigit()
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(session.compacting ? "Compacting the context" : "Context: \(AgentsView.contextLine(used: session.contextUsed, window: session.contextWindow) ?? "")")
                    .popover(isPresented: $contextOpen, arrowEdge: .bottom) {
                        ContextMeter(fraction: fraction, line: AgentsView.contextLine(used: session.contextUsed, window: session.contextWindow) ?? "",
                                     compacting: session.compacting, canCompact: ContextMeter.canCompact(session.status)) {
                            contextOpen = false
                            onCompact()
                        }
                    }
                } else {
                    WindowContextRing(fraction: fraction, compacting: session.compacting)
                        .help(session.compacting ? "Compacting the context"
                              : AgentsView.contextLine(used: session.contextUsed, window: session.contextWindow) ?? "")
                }
            }
            if let ticket {
                Button(action: onTicket) {
                    // Short of room the ticket's glyph alone; its id stays in the help.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            Image(systemName: "rectangle.split.2x1").font(.system(size: 12))
                            Text(ticket.id).font(.system(size: 12)).lineLimit(1)
                        }
                        Image(systemName: "rectangle.split.2x1").font(.system(size: 12))
                    }
                    .padding(.horizontal, 9).frame(height: 26)
                    .background(WindowChrome.raised, in: .rect(cornerRadius: 7, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("The ticket this session runs for: \(ticket.id) · \(ticket.title)")
            }
        } trailing: {
            Menu {
                Button("Rename…", systemImage: "pencil") { renaming.wrappedValue = true }
                Button("Let Claude name it", systemImage: "sparkles") { onRename("") }
                    .disabled(!session.renamed)
                Divider()
                Button("Fork", systemImage: "arrow.branch", action: onFork)
                    .help("A new session with this conversation; its first message brings the history along")
                if let onSideQuestion {
                    Button("Ask a side question…", systemImage: "bubble.left", action: onSideQuestion)
                        .help("/btw: a read-only fork answers beside the thread, without stopping the turn")
                }
                if let export {
                    Divider()
                    Button("Save as Markdown…", systemImage: "square.and.arrow.down", action: export.save)
                    Button("Copy as Markdown", systemImage: "doc.on.doc", action: export.copy)
                    Button("Open in a new window", systemImage: "macwindow.badge.plus", action: export.window)
                }
                if let terminal {
                    Button("Open in terminal view", systemImage: "apple.terminal", action: terminal.open)
                        .disabled(terminal.refusal != nil)
                        .help(terminal.refusal ?? "The agent's own terminal, inside Luna, resuming this session; close it to send from here again")
                }
                if let closeWhenDone {
                    Toggle(isOn: closeWhenDone) { Label("Close when it finishes", systemImage: "checkmark.circle.badge.xmark") }
                        .help("Three minutes after a turn ends with nothing waiting on you, it moves to Previous sessions")
                }
                if let pr {
                    Button("Open PR #" + String(prNumber ?? 0), systemImage: "arrow.triangle.pull") { NSWorkspace.shared.open(pr) }
                }
                if ticket == nil, canSaveAsTask {
                    Divider()
                    Button("Save as task", systemImage: "plus.rectangle.on.rectangle", action: onSaveAsTask)
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 14))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .foregroundStyle(.secondary)
            .help("Rename, Fork, the pull request, Save as task")
            .accessibilityLabel("More")
            InspectorToggle(isOn: $inspector)
        }
    }

    /// "▢ luna-notch  ⑂ fix/hook-state · PR #29": the folder, the branch, and the
    /// pull request as a link in the accent.
    private func place(pr: URL?, number: Int?) -> some View {
        HStack(spacing: 5) {
            Label(session.cwd.lastPathComponent, systemImage: "folder")
            if let branch { Label(branch, systemImage: "arrow.triangle.branch") }
            if let pr, let number {
                Text("·")
                Link("PR #\(number)", destination: pr).foregroundStyle(SettingsTheme.accent)
            }
        }
        .labelStyle(PlaceLabelStyle())
        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        .help(AgentsView.place(folder: session.cwd.path, branch: branch, pullRequest: number))
    }
}

/// A place line's piece: a small glyph close to its word.
private struct PlaceLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.font(.system(size: 9.5))
            configuration.title
        }
    }
}

/// How full the context is, as a ring and its percent, on the window's light or dark page
/// (the island's `ContextRing` is drawn for black): the accent on a faint track, amber past 80 %.
struct WindowContextRing: View {
    let fraction: Double
    let compacting: Bool

    /// Past 80 % the ring turns amber: time to compact.
    nonisolated static func warns(_ fraction: Double) -> Bool { fraction >= 0.8 }

    var body: some View {
        let ink = Self.warns(fraction) ? Color(hex: BotState.approval.hex) : SettingsTheme.accent
        HStack(spacing: 6) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.1), lineWidth: 3)
                Circle().trim(from: 0, to: fraction).stroke(ink, style: StrokeStyle(lineWidth: 3, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
            }
            .padding(1.5)
            .frame(width: 18, height: 18)
            Text(compacting ? "Compacting" : "\(Int((fraction * 100).rounded()))%")
                .font(.system(size: 11.5).monospacedDigit()).foregroundStyle(.secondary)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Context \(Int((fraction * 100).rounded())) percent full")
    }
}

/// The inspector beside the detail: our own column, resizable from its
/// leading edge between the inspector's min and max, its tab strip at the
/// window's top like the detail's band.
/// How wide the inspector may be in the room the window leaves: the width it
/// was dragged to while there is room, else narrower, so the thread keeps
/// its share and the row never runs past the window's right edge.
enum InspectorFit {
    /// What the thread keeps beside the inspector.
    static let threadShare: CGFloat = 320
    /// The narrowest the inspector is drawn, however small the window.
    static let floor: CGFloat = 280

    /// `available`: the detail's width, thread and inspector together; 0 before it is measured.
    nonisolated static func fitted(_ width: CGFloat, in available: CGFloat) -> CGFloat {
        guard available > 0 else { return width }
        return max(floor, min(width, available - threadShare))
    }
}

struct InspectorColumn<Content: View>: View {
    @Binding var width: CGFloat
    /// The detail's width, thread and inspector together (`InspectorFit`).
    var available: CGFloat = 0
    @ViewBuilder let content: () -> Content
    @State private var dragStart: CGFloat?

    var body: some View {
        content()
            .frame(width: InspectorFit.fitted(width, in: available))
            .frame(maxHeight: .infinity)
            .ignoresSafeArea(edges: .top)
            .background(SettingsTheme.page)
            .overlay(alignment: .leading) {
                // A hairline, with a wider grip to drag.
                Rectangle().fill(WindowChrome.hairline).frame(width: 1)
                    .frame(width: 8)
                    .contentShape(.rect)
                    .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { g in
                            let start = dragStart ?? InspectorFit.fitted(width, in: available)
                            dragStart = start
                            width = Self.clamped(start - g.translation.width)
                        }
                        .onEnded { _ in dragStart = nil })
                    .offset(x: -4)
                    .ignoresSafeArea(edges: .top)
            }
    }

    nonisolated static func clamped(_ width: CGFloat) -> CGFloat {
        min(AgentsView.inspectorWidth.max, max(AgentsView.inspectorWidth.min, width))
    }
}
