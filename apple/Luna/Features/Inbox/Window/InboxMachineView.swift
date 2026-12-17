import LunaMachine
import LunaDesign
import SwiftUI
import BuddyEngine

/// The window's Inbox while the Luna machine works it out, as the Inbox Redesign Study's Option A draws it: one stream
/// whose question is "what needs me", source chips (All · Tickets · PRs · Setup, then Slack and Teams, whose threads keep
/// their own pane) instead of tabs, Slack's group headers (Needs you, Waiting), one row for every source (a tile, the title
/// in bold, priority, how long it waited, why, where from) and the picked one's pane on the right with its verbs. Late and
/// pressing sort on top. Its keys are the registry's (`InboxKeySurface` over the ticket's own); a gate is answered by the
/// ticket's one path (`TicketVerbs`), and an action that is off carries the machine's reason.
struct InboxMachineView: View {

    let board: Board
    let rows: [InboxMachine.Row]
    let facts: Inbox.Facts
    @Binding var tab: String
    @Binding var focused: String?
    let desk: KeyDesk
    let verbs: TicketVerbs?
    let onOpen: (UUID) -> Void
    let onOpenSession: (UUID) -> Void
    var onPrompt: (TicketGateKeys.Action, UUID) -> KeyPrompt? = { _, _ in nil }
    var onGate: (TicketGateKeys.Action, UUID) -> Void = { _, _ in }
    var extras: [InboxExtraTab] = []
    /// The views' letters, as on the board.
    var views: (BoardViewKeys.Facts, (BoardViewKeys.Action) -> Void) = (.init(), { _ in })
    var inbox: InboxMachine = .shared
    var store: BoardStore = .shared
    var runs: RunController = .shared
    var git: GitStore = .shared
    var hooks: HookServer = .shared
    var now: Date = Date()

    @State private var digestRow: String?
    @Environment(BoardNavigator.self) private var nav
    @FocusState private var hasFocus: Bool
    @Namespace private var underline
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var extra: InboxExtraTab? { extras.first { $0.id == tab } }
    private var chosen: InboxMachine.Source { InboxMachine.Source(rawValue: tab) ?? .all }
    private var groups: [InboxMachine.Group] { InboxMachine.stream(rows, source: chosen) }
    private var shown: [InboxMachine.Row] { groups.flatMap(\.rows) }
    private var offline: String? { inbox.source?.refusal }
    private var items: [MachineInbox.Item] { rows.compactMap(\.item) }
    private var acts: InboxMachineVerbs { InboxMachineVerbs(inbox: inbox, refuse: { store.refuse($0) }) }

    var body: some View {
        let chips = InboxMachine.chips(rows, more: extras.map(\.tab))
        VStack(spacing: 0) {
            chipRow(chips)
            if let extra {
                extra.content().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .focusable(!extra.ownsKeys).focusEffectDisabled().focused($hasFocus)
                    .onKeyPress(phases: .down) { press in
                        guard !extra.ownsKeys, !BoardView.isTyping() else { return .ignored }
                        return extra.onKey(BoardView.key(press), press.modifiers) ? .handled : .ignored
                    }
                    .onAppear { hasFocus = !extra.ownsKeys }
            } else {
                VStack(spacing: 0) {
                    if nav.inboxDigest { InboxDigestView(groups: digestGroups, since: inbox.source?.digest?.sinceAt, now: now, focused: Binding(get: { pickedDigest }, set: { digestRow = $0 }), offline: offline, onOpen: onOpen, onSeen: seen, onBack: { nav.inboxDigest = false }) }
                    else { stream(chips) }
                    KeyFooter(desk: desk)
                }
                .surfaceKeys(desk, nav.inboxDigest ? digestSource : keySource(chips))
            }
        }
        .overlay(alignment: .bottom) {
            if let d = inbox.lastDone { ChatUndoToast(line: "Done: \(d.name)", count: 1, onUndo: { acts.undo() }, onExpire: { _ in inbox.forgetDone(d.id) }).id(d.id) }
        }
        .animation(Motion.pop(reduceMotion), value: inbox.lastDone?.id)
        .onAppear(perform: follow)
        .onChange(of: shown.map(\.id)) { _, _ in follow() }
        .onDisappear { nav.inboxDigest = false }
    }

    /// An item acted on leaves: the next one takes the ring, so the keys go on.
    private func follow() {
        let ids = shown.map(\.id)
        if focused.map({ !ids.contains($0) }) ?? true { focused = ids.first }
    }

    // MARK: - Chips

    /// One row of chips; counts add up to All's. Approve all stays on its right wherever two or more gates are in the stream.
    private func chipRow(_ chips: [Inbox.Tab]) -> some View {
        HStack(alignment: .center, spacing: 6) {
            ForEach(chips) { c in
                let on = tab == c.id
                Button { tab = c.id; nav.inboxDigest = false } label: {
                    HStack(spacing: 5) {
                        if let symbol = c.symbol { Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)) }
                        Text(c.label)
                        Text("\(c.count)").monospacedDigit().foregroundStyle(on ? SettingsTheme.accent : Color.secondary.opacity(0.8))
                    }
                    .font(.system(size: 12, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? SettingsTheme.accent : Color.primary.opacity(0.75))
                    .padding(.horizontal, 10).frame(height: 26)
                    .background(on ? SettingsTheme.accentWash : Color.primary.opacity(0.05), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            Spacer(minLength: 8)
            if let accessory = extra?.accessory { accessory() }
            if extra == nil, case let n = InboxMachine.together(items, name: name).count, n >= 2 {
                Button { if let prompt = acts.approveAll(items, board: board) { desk.ask(prompt) } } label: {
                    HStack(spacing: 6) {
                        Text("Approve all \(n)…")
                        InspectorKeycap(keys: "A")
                    }
                }
                .buttonStyle(InspectorButtonStyle(tone: .tinted))
                .disabled(offline != nil)
                .help(offline ?? "Every gate here one yes answers, each through the Harness. A question lists them first.")
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 9)
        .overlay(alignment: .bottom) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
        .animation(Motion.select(reduceMotion), value: tab)
    }

    // MARK: - The stream

    private func stream(_ chips: [Inbox.Tab]) -> some View {
        GeometryReader { g in
            let listWidth = picked == nil ? nil : InboxPaneLayout.list(available: g.size.width)
            HStack(spacing: 0) {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            if let why = offline, board.machine?.readOnly == nil { BoardOfflineCard(why: why, readAt: inbox.source?.readAt, now: now, retry: BoardOfflineCard.reconnect).padding(.horizontal, -16).padding(.top, -12) }
                            if let line = inbox.source?.digest?.line { digestStrip(line) }
                            if !inbox.results.isEmpty { InboxResultsCard(results: inbox.results) { inbox.closeResults() } }
                            if shown.isEmpty { empty }
                            ForEach(groups) { group in
                                groupHeader(group)
                                ForEach(group.rows) { row in
                                    view(row, paneShown: listWidth != nil)
                                        .id(row.id)
                                        .contentShape(.rect)
                                        .onTapGesture { focused = row.id; desk.refocus() }
                                        .transition(.opacity.combined(with: .scale(scale: Motion.scale(0.96, reduceMotion))))
                                }
                            }
                        }
                        .frame(maxWidth: listWidth == nil && !shown.isEmpty ? .infinity : listWidth ?? InboxPaneLayout.column, alignment: .leading)
                        .padding(.horizontal, 20).padding(.vertical, 14)
                        .frame(maxWidth: .infinity, alignment: shown.isEmpty ? .center : .leading)
                        .animation(Motion.select(reduceMotion), value: shown.map(\.id))
                    }
                    .onChange(of: focused) { _, id in if let id { withAnimation(Motion.select(reduceMotion)) { scroll.scrollTo(id) } } }
                }
                .frame(width: listWidth.map { $0 + 40 })
                if let row = picked, let listWidth {
                    let pane = g.size.width - listWidth - 40
                    Rectangle().fill(WindowChrome.hairline).frame(width: 1)
                    self.pane(row, width: pane).frame(width: pane - 1).frame(maxHeight: .infinity).background(SettingsTheme.page).transition(.move(edge: .trailing))
                }
            }
        }
        .animation(Motion.select(reduceMotion), value: picked?.id)
    }

    private func groupHeader(_ group: InboxMachine.Group) -> some View {
        HStack(spacing: 6) {
            Text(group.title.uppercased()).font(.system(size: 10.5, weight: .bold)).tracking(0.4).foregroundStyle(.secondary)
            Text("\(group.rows.count)").font(.system(size: 10.5)).monospacedDigit().foregroundStyle(.tertiary)
        }
        .padding(.top, 4).padding(.horizontal, 4)
    }

    /// An empty stream says what fills it, and keeps the chips so you see which one is on.
    private var empty: some View {
        let read = inbox.source?.readAt != nil
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: read ? "checkmark.circle" : "arrow.triangle.2.circlepath").foregroundStyle(read ? InspectorInk.added : Color.secondary)
                Text(read ? chosen.emptyLine : "Nothing was read from the Harness yet.").fontWeight(.medium)
            }
            if read { Text("Gates, questions, failed runs and pull requests that wait on you land here, late and pressing first. e marks one done, s puts it off.").foregroundStyle(.secondary) }
        }
        .font(.system(size: 12.5))
        .padding(.vertical, 12).padding(.horizontal, 14)
        .transition(.opacity)
    }

    private func digestStrip(_ line: String) -> some View {
        let since = inbox.source?.digest?.sinceAt
        return HStack(spacing: 8) {
            Image(systemName: "newspaper").font(.system(size: 12.5)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(Self.since(since, now: now) + ": " + line).font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 8)
            Button { nav.inboxDigest = true } label: {
                HStack(spacing: 6) { Text("Open"); InspectorKeycap(keys: "D") }
            }
            .buttonStyle(InspectorButtonStyle(tone: .grey, height: 24))
            Button("Mark seen", action: seen).buttonStyle(InspectorButtonStyle(tone: .grey, height: 24)).disabled(offline != nil).help(offline ?? "What changes from here on is the next digest")
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(WindowChrome.raised, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }

    /// "Since Thu 18:40", "Since 18:40", "So far".
    nonisolated static func since(_ at: Date?, now: Date, calendar: Calendar = .current) -> String {
        guard let at else { return "So far" }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = calendar.isDate(at, inSameDayAs: now) ? "HH:mm" : now.timeIntervalSince(at) < 6 * 86_400 ? "EEE HH:mm" : "d MMM"
        return "Since " + f.string(from: at)
    }

    private func name(_ item: MachineInbox.Item) -> String { InboxMachine.name(item, board: board) ?? item.title }
    private func task(_ row: InboxMachine.Row) -> BoardTask? { row.task.flatMap { id in board.tasks.first { $0.id == id } } }

    // MARK: - A row

    /// One row for every source: its tile, the title in bold with priority and how long it waited, why, where from; the
    /// picked one carries Snooze and Done, labelled, and its one primary verb.
    private func view(_ row: InboxMachine.Row, paneShown: Bool) -> some View {
        let on = focused == row.id, t = task(row)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                tile(row)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        if let item = row.item { unseen(item) }
                        Text(title(row)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        if let b = InboxChat.badge(row.item?.priority.flatMap(InboxSay.priority)) { ChatPriorityBadge(badge: b) }
                        Spacer(minLength: 6)
                        InboxWaitChip(since: row.since == .distantPast ? nil : row.since, overdue: row.overdue, now: now)
                    }
                    Text(why(row)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Text(InboxMachine.pill(row.split)).foregroundStyle(row.split == .failed ? InspectorInk.removed : Color.secondary)
                        if let p = board.project(t?.projectId) {
                            HStack(spacing: 5) {
                                Circle().fill(Color(hex: BoardPalette.hex(p.hue))).frame(width: 6, height: 6)
                                Text(p.name)
                            }
                        }
                    }
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 1)
                }
            }
            // The pane carries the verbs once while it shows.
            if on, !paneShown { actions(row) }
        }
        .padding(.vertical, 10).padding(.horizontal, 12)
        .modifier(InboxRowFrame(on: on))
    }

    /// The source's mark: its glyph on a wash, red for a run that gave up.
    private func tile(_ row: InboxMachine.Row) -> some View {
        let alarm = row.split == .failed
        let symbol = row.item.map(InboxMachine.symbol) ?? "questionmark.circle"
        return Image(systemName: symbol).font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(alarm ? InspectorInk.removed : SettingsTheme.accent)
            .frame(width: 28, height: 28)
            .background(alarm ? Color(hex: BotState.error.hex).opacity(0.14) : SettingsTheme.accentWash, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityHidden(true)
    }

    private func title(_ row: InboxMachine.Row) -> String {
        switch row {
        case .local(let item): item.ticket
        case .machine(let item): InboxMachine.name(item, board: board).map { "\($0) · \(item.title)" } ?? item.title
        }
    }

    private func why(_ row: InboxMachine.Row) -> String {
        switch row {
        case .local(let item): item.text
        case .machine(let item): Self.details(item, now: now)
        }
    }

    /// The picked row's own verbs: Snooze and Done with their keys, and the one that goes where it is handled.
    private func actions(_ row: InboxMachine.Row) -> some View {
        HStack(spacing: 6) {
            if let item = row.item {
                labelled("Snooze", "moon.zzz", "s") { desk.ask(acts.snooze(item, name: name(item))) }
                labelled("Done", "checkmark", "e") { acts.done(item, name: name(item)) }
            }
            Spacer(minLength: 6)
            primary(row)
        }
        .disabled(false)
        .padding(.top, 2)
    }

    private func labelled(_ title: String, _ symbol: String, _ key: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 10.5))
                Text(title)
                InspectorKeycap(keys: key)
            }
        }
        .buttonStyle(InspectorButtonStyle(tone: .grey, height: 24))
        .disabled(offline != nil)
        .help(offline ?? "\(title) (\(key))")
    }

    /// One primary verb a kind of row: a gate is approved (or shipped), a held request answered, the rest opened.
    @ViewBuilder private func primary(_ row: InboxMachine.Row) -> some View {
        switch row {
        case .local(let item):
            Button { open(row) } label: { Text(item.question != nil || item.approval != nil ? "Answer…" : "Open") }.buttonStyle(InspectorButtonStyle(tone: .primary, height: 24))
        case .machine(let item):
            if item.split == .approve, item.kind == .ticket, let t = task(row) {
                let ship = t.machine?.state == "awaiting_ship", why = off(t, item, "approve")
                Button { if let prompt = onPrompt(ship ? .ship : .approve, t.id) { desk.ask(prompt) } } label: {
                    HStack(spacing: 6) { Text(ReviewWords.approval(store.tickets?.tickets[MachineBoardMap.wire(t.id)]).verb); InspectorKeycap(keys: "a", onAccent: true) }
                }
                .buttonStyle(InspectorButtonStyle(tone: .primary, height: 24)).disabled(why != nil).help(why ?? "Asked first")
            } else {
                Button { open(row) } label: { HStack(spacing: 6) { Text(Self.openTitle(item)); InspectorKeycap(keys: "↩", onAccent: true) } }
                    .buttonStyle(InspectorButtonStyle(tone: .primary, height: 24)).disabled(InboxMachine.place(item) == .nowhere)
                    .help(Self.offReasons(item) ?? "Where it is acted on (↩)")
            }
        }
    }

    // MARK: - The pane

    /// The picked item as the study's five layers (`InboxPaneView`): the decision with its verbs, what each verb does, the facts, the
    /// evidence of its kind, and the context rail.
    private func pane(_ row: InboxMachine.Row, width: CGFloat) -> some View {
        let t = task(row)
        let pull: GitPull? = row.item.flatMap { $0.kind == .pr ? InboxMachine.pullID($0.key).flatMap { git.pull($0) } : nil }
        let layers = InboxMachine.layers(row, ticket: t.flatMap { store.tickets?.tickets[MachineBoardMap.wire($0.id)] }, pull: pull, project: board.project(t?.projectId)?.name, now: now)
        let local: Inbox.Item? = if case .local(let item) = row { item } else { nil }
        return InboxPaneView(row: row, layers: layers, title: title(row), tile: AnyView(tile(row)), verbs: AnyView(paneVerbs(row)),
                             answer: local.map { AnyView(answer($0)) }, task: t, source: store.tickets, pull: pull, width: width, now: now,
                             onOpenTicket: { open(row) })
            .id(row.id)
    }

    /// Every verb the item has, once: its primary, the others, Snooze and Done.
    private func paneVerbs(_ row: InboxMachine.Row) -> some View {
        WrapLayout(spacing: 6) {
            switch row {
            case .local(let item):
                if let s = facts.sessions[item.taskId] { Button("Open session") { onOpenSession(s) }.buttonStyle(InspectorButtonStyle(tone: .grey)) }
                Button("Open ticket") { onOpen(item.taskId) }.buttonStyle(InspectorButtonStyle(tone: .grey))
            case .machine(let item):
                if let t = task(row), item.kind == .ticket {
                    if item.split == .approve {
                        primaryButton(ReviewWords.approval(store.tickets?.tickets[MachineBoardMap.wire(t.id)]).verb, t.machine?.state == "awaiting_ship" ? .ship : .approve, t, item)
                        ask("Send back…", .sendBack, t, item, "request_changes", row)
                    }
                    if item.split == .failed { ask("Retry…", .retry, t, item, "approve", row) }
                }
                if let t = task(row), item.kind == .budget { ask("Raise…", .raise, t, item, "raise", row) }
                Button { open(row) } label: { HStack(spacing: 6) { Text(Self.openTitle(item)); InspectorKeycap(keys: "↩") } }
                    .buttonStyle(InspectorButtonStyle(tone: .grey)).disabled(InboxMachine.place(item) == .nowhere)
                    .help(Self.offReasons(item) ?? "Where it is acted on (↩)")
                labelled("Snooze", "moon.zzz", "s") { desk.ask(acts.snooze(item, name: name(item))) }
                labelled("Done", "checkmark", "e") { acts.done(item, name: name(item)) }
            }
        }
    }

    private func primaryButton(_ title: String, _ key: TicketGateKeys.Action, _ t: BoardTask, _ item: MachineInbox.Item) -> some View {
        let why = off(t, item, "approve")
        return Button { if let prompt = onPrompt(key, t.id) { desk.ask(prompt) } } label: {
            HStack(spacing: 6) { Text(title); InspectorKeycap(keys: "a", onAccent: true) }
        }
        .buttonStyle(InspectorButtonStyle(tone: .primary)).disabled(why != nil).help(why ?? "Asked first")
    }

    @ViewBuilder private func answer(_ item: Inbox.Item) -> some View {
        if let q = item.question {
            QuestionCard(question: q) { hooks.answerQuestion($0, for: q.id) }
        } else if let a = item.approval {
            let ask = Inbox.ApprovalAsk(tool: a.tool)
            ApprovalCard(kind: ask.cardKind, detail: a.command, reason: nil, title: ask.title) { hooks.decide($0, for: a.id) }
        }
    }

    /// Not looked at yet.
    @ViewBuilder private func unseen(_ item: MachineInbox.Item) -> some View {
        if item.seenAt == nil { Circle().fill(SettingsTheme.accent).frame(width: 6, height: 6).accessibilityLabel("New") }
    }

    /// The machine's reason against one of a ticket's actions, or that it is away.
    private func off(_ t: BoardTask, _ item: MachineInbox.Item, _ action: String) -> String? {
        if let offline { return offline }
        if let readOnly = board.machine?.readOnly { return readOnly }
        guard let found = t.machine?.action(action) else { return item.action(action).flatMap { $0.allowed ? nil : $0.reason } }
        return found.allowed ? nil : found.reason ?? "It can't be done now."
    }

    private func ask(_ title: String, _ key: TicketGateKeys.Action, _ t: BoardTask, _ item: MachineInbox.Item, _ action: String, _ row: InboxMachine.Row) -> some View {
        let why = off(t, item, action)
        return Button(title) { focused = row.id; if let prompt = onPrompt(key, t.id) { desk.ask(prompt) } }
            .buttonStyle(InspectorButtonStyle(tone: .grey)).disabled(why != nil).help(why ?? title)
    }

    nonisolated static func openTitle(_ item: MachineInbox.Item) -> String {
        switch item.kind {
        case .ticket where item.split == .review: "Answer"
        case .pr: "Open in Git"
        case .slack: "Reply"
        case .ticketDraft, .complianceDraft: "Read it"
        case .base: "Open Repos"
        case .mcp: "Settings"
        case .ticket, .budget, .jira, .unknown: "Open"
        }
    }

    /// Each action the machine has against itself, in its words.
    nonisolated static func offReasons(_ item: MachineInbox.Item) -> String? {
        let off = item.actions.filter { !$0.allowed }.compactMap { a in a.reason.map { "\(a.id.replacingOccurrences(of: "_", with: " ").sentence): \($0)" } }
        return off.isEmpty ? nil : off.joined(separator: "\n")
    }

    /// What it waits for, and whether the machine answers it by itself.
    nonisolated static func details(_ item: MachineInbox.Item, now: Date) -> String {
        var parts = [item.why]
        if let at = item.gate?.autoAt { parts.append(at > now ? "the Harness answers it in \(Inbox.span(at.timeIntervalSince(now)))" : "the Harness answers it now") }
        else if let why = item.gate?.autoOff { parts.append("waits for you: \(why)") }
        if let off = InboxQueue.machineOff(item) { parts.append(off) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // MARK: - Doing

    private func open(_ row: InboxMachine.Row) {
        switch row {
        case .local(let item): if item.question == nil, item.approval == nil { onOpen(item.taskId) }
        case .machine(let item):
            // Its ticket opens beside the list; anything else where it is acted on.
            if let t = task(row), case .ticket = InboxMachine.place(item) { onOpen(t.id); InboxMachine.seen(item, inbox: inbox) }
            else { InboxMachine.open(item, inbox: inbox, nav: nav) }
        }
    }

    private func seen() { Task { if let why = await inbox.digestSeen() { store.refuse(why) } else { nav.inboxDigest = false } } }

    // MARK: - Keys

    private var picked: InboxMachine.Row? { shown.first { $0.id == focused } }

    private func ticketFacts(_ row: InboxMachine.Row?) -> TicketKeyFacts {
        let t = row.flatMap(task)
        return TicketKeyFacts.of(t, ticket: verbs?.ticket(t?.id), detail: nil, board: board, runs: runs, onBoard: false)
    }

    private func keySource(_ chips: [Inbox.Tab]) -> KeySource {
        let row = picked, shown = shown, items = items
        var f = InboxKeySurface.Facts()
        f.ticket = ticketFacts(row)
        f.row = row.map { $0.item == nil ? .local : .machine } ?? .none
        f.hasRows = !shown.isEmpty
        f.together = InboxMachine.together(items, name: name).count
        f.offline = offline
        f.canUndo = inbox.lastDone != nil
        return KeySource([
            .surface(InboxKeySurface.self, facts: { f }, run: { run($0, $1, chips, shown, row) }, prompt: { action in
                switch action {
                case .approveAll: acts.approveAll(items, board: board)
                case .ship: row?.task.flatMap { onPrompt(.ship, $0) }
                case .snooze: row?.item.map { acts.snooze($0, name: name($0)) }
                default: nil
                }
            }),
            .surface(TicketGateKeys.self, facts: { f.ticket }, run: { action, _ in if let id = row?.task { onGate(action, id) } }, prompt: { action in row?.task.flatMap { onPrompt(action, $0) } }),
            .surface(BoardViewKeys.self, facts: {
                var f = views.0
                f.digest = true
                return f
            }, run: { action, _ in action == .digest ? nav.inboxDigest = true : views.1(action) }),
        ])
    }

    private func run(_ action: InboxKeySurface.Action, _ stroke: KeyStroke, _ chips: [Inbox.Tab], _ shown: [InboxMachine.Row], _ row: InboxMachine.Row?) {
        let ids = shown.map(\.id), splits = chips.map(\.id)
        switch action {
        case .up: focused = InboxMachine.walk(ids, from: focused, -1)
        case .down: focused = InboxMachine.walk(ids, from: focused, 1)
        case .first: focused = ids.first
        case .last: focused = ids.last
        case .previousChip: tab = InboxMachine.step(splits, from: tab, -1)
        case .nextChip: tab = InboxMachine.step(splits, from: tab, 1)
        case .chip: if let n = stroke.digit, splits.indices.contains(n - 1) { tab = splits[n - 1] }
        case .undo: acts.undo()
        case .open: if let row { open(row) }
        case .done: if let item = row?.item { acts.done(item, name: name(item)) }
        case .close: focused = nil
        case .approveAll, .ship, .snooze: break
        }
    }

    // MARK: - The digest

    private var digestGroups: [InboxDigestView.Group] { InboxDigestView.groups(inbox.source?.digest, board: board) }

    /// The first until one is picked, so `o` always has one.
    private var pickedDigest: String? {
        let ids = digestGroups.flatMap(\.rows).map(\.id)
        return digestRow.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
    }

    private var digestSource: KeySource {
        let ids = digestGroups.flatMap(\.rows).map(\.id), picked = pickedDigest
        let f = DigestKeySurface.Facts(hasRows: !ids.isEmpty, picked: picked != nil, offline: offline)
        return KeySource([.surface(DigestKeySurface.self, facts: { f }, run: { action, _ in
            switch action {
            case .open: if let id = picked.flatMap(UUID.init(uuidString:)) { onOpen(id) }
            case .seen: seen()
            case .up: digestRow = InboxMachine.walk(ids, from: picked, -1)
            case .down: digestRow = InboxMachine.walk(ids, from: picked, 1)
            case .close: nav.inboxDigest = false
            }
        })])
    }
}

/// The Inbox's row: raised, ringed in the accent when it is the one picked.
struct InboxRowFrame: ViewModifier {
    let on: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .background(WindowChrome.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(on ? SettingsTheme.accent : Color.primary.opacity(0.07), lineWidth: on ? 1.5 : 1))
            .animation(Motion.press(reduceMotion), value: on)
    }
}

/// How long it waited; red once the machine says it is past its time.
struct InboxWaitChip: View {
    let since: Date?
    var overdue = false
    let now: Date

    var body: some View {
        if let since {
            HStack(spacing: 4) {
                Image(systemName: "timer").font(.system(size: 9.5, weight: .semibold))
                Text(Inbox.span(now.timeIntervalSince(since)) + (overdue ? " · overdue" : "")).monospacedDigit()
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(overdue ? InspectorInk.removed : Color.secondary)
            .padding(.horizontal, 7).padding(.vertical, 1)
            .background(overdue ? Color(hex: BotState.error.hex).opacity(0.16) : Color.primary.opacity(0.05), in: Capsule())
            .fixedSize()
        }
    }
}

/// What an approve-all came to, row by row, until it is closed.
struct InboxResultsCard: View {
    let results: [InboxMachine.Result]
    let close: () -> Void

    nonisolated static func title(_ results: [InboxMachine.Result]) -> String {
        let ok = results.filter { $0.why == nil }.count
        return ok == results.count ? "Approved \(ok)" : "Approved \(ok) of \(results.count)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(Self.title(results)).font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Button(action: close) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Close")
            }
            ForEach(results) { r in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: r.why == nil ? "checkmark" : "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(r.why == nil ? InspectorInk.added : InspectorInk.removed)
                        .accessibilityLabel(r.why == nil ? "Approved" : "Not approved")
                    Text(r.name).font(.system(size: 12, weight: .semibold))
                    if let why = r.why { Text(why).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(InboxRowFrame(on: false))
    }
}
