import SwiftUI
import LunaDesign
import AppKit
import LunaMachine
import BuddyEngine

/// Inbox → Slack, as the Inbox study's Slack screen draws it: the list on
/// the left (430 pt: Needs a reply, Waiting on others, Settled by your rules
/// folded), the thread on the right (its header, why its priority, the
/// messages read when picked and never kept, the reply box, the foot's Make
/// a ticket, Snooze and Done). Every action is asked of the machine through
/// `SlackInbox` and `InboxSlackPane`, and only from your click or key: a reply is
/// sent only by Reply (or ⌘↩ in its box), a ticket is made only by the ticket sheet's button.
/// With no machine the tab says to connect one.
struct InboxSlackView: View {
    let board: Board
    /// A ticket in the inspector: Open ticket.
    let onOpen: (UUID) -> Void

    @Environment(InboxSlackPane.self) private var pane
    @Environment(BoardStore.self) private var store
    @Environment(IslandState.self) private var islandState
    @State private var keys = KeyDesk()
    @FocusState private var replyFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The study's list.
    nonisolated static let listWidth: CGFloat = 430

    var body: some View {
        let slack = pane.slack
        let now = slack.now
        let groups = InboxSlack.groups(slack.sections, open: pane.openGroups)
        let ids = InboxSlack.ids(groups)
        VStack(spacing: 0) {
            HarnessGate(subject: .init(name: "Slack"), isSetUp: slack.isSetUp) {
                panes(groups, slack: slack, now: now)
                KeyFooter(desk: keys)
            }
        }
        .modifier(MachineSlackKeys(desk: keys, source: slack.isSetUp ? source(groups, slack: slack, now: now) : nil))
        .overlay(alignment: .bottom) {
            if let d = pane.lastDone {
                ChatUndoToast(line: d.line, count: pane.doneCount, onUndo: { pane.undo() }, onExpire: { pane.forgetUndo($0) })
            }
        }
        .animation(Motion.pop(reduceMotion), value: pane.lastDone?.id)
        .onAppear { pane.follow(ids) }
        .onChange(of: ids) { _, now in pane.follow(now) }
        .onChange(of: pane.replyFocusAsks) { _, _ in replyFocused = true }
        // Read when picked, and again when a read brings a new message to it.
        .task(id: InboxSlack.threadKey(pane.item)) {
            guard let id = pane.selected else { return }
            await pane.loadThread(id)
        }
        // Left: the thread shown goes; it's read again when the tab shows.
        .onDisappear { pane.left() }
        .sheet(isPresented: Bindable(pane).watching) { SlackWatchesSheet(slack: slack, close: { pane.watching = false }) }
        .sheet(isPresented: Binding(get: { pane.ticketing != nil }, set: { if !$0 { pane.ticketing = nil } })) {
            if let id = pane.ticketing, let item = slack.item(id) {
                SlackTicketSheet(item: item, slack: slack, close: { pane.ticketing = nil })
            }
        }
    }

    /// The machine's keys, as they stand for the picked row.
    private func source(_ groups: [InboxSlack.Group], slack: SlackInbox, now: Date) -> KeySource {
        let pane = pane, store = store, onOpen = onOpen
        return KeySource([.surface(SlackKeys.self, facts: { Self.facts(pane.item, slack: slack, board: store.board, groups: groups) },
                                   run: { action, stroke in
                                       pane.perform(action, stroke: stroke, groups: groups, store: store, onOpen: onOpen)
                                   })])
    }

    static func facts(_ item: SlackItem?, slack: SlackInbox, board: Board, groups: [InboxSlack.Group]) -> SlackKeys.Facts {
        var f = SlackKeys.Facts()
        f.off = item.map { $0.machine.off }
        f.priority = item?.priority
        f.isDone = item?.doneAt != nil
        f.waitsOnOthers = item?.machine.split == .waitingOnOthers
        f.hasLink = item.map { slack.permalink($0.id) != nil } ?? false
        if let item, case .open = InboxSlack.ticket(item, board: board) { f.hasTicket = true }
        f.hasRows = !InboxSlack.ids(groups).isEmpty
        f.reading = slack.reading
        if slack.machineDown { f.offline = "the Harness isn't connected" }
        return f
    }

    private func panes(_ groups: [InboxSlack.Group], slack: SlackInbox, now: Date) -> some View {
        HStack(spacing: 0) {
            list(groups, slack: slack, now: now)
                .frame(width: Self.listWidth)
            Rectangle().fill(WindowChrome.hairline).frame(width: 1)
            Group {
                if let item = pane.item {
                    threadPane(item, slack: slack, now: now)
                } else {
                    ChatPickPrompt(symbol: InboxSlack.symbol,
                                   text: slack.sections.open == 0 ? "Nothing in Slack needs you." : "Pick a row to read its thread.")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(WindowChrome.raised)
        }
    }

    // MARK: - The list

    private func list(_ groups: [InboxSlack.Group], slack: SlackInbox, now: Date) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                machineHead(slack, now: now)
                if let notice = InboxSlack.notice(state: slack.state, sections: slack.sections, reading: slack.reading) {
                    noticeView(notice, slack: slack, now: now).padding(.horizontal, 2).padding(.vertical, 6)
                }
                ForEach(groups) { g in
                    ChatGroupHeader(title: g.title, detail: g.detail, folds: g.folds, open: g.open,
                                    help: g.open ? "Fold them away" : g.id == "settled" ? "What the rules settled: no reply needed" : "Show them") {
                        withAnimation(Motion.select(reduceMotion)) { pane.openGroups.formSymmetricDifference([g.id]) }
                    }
                    if g.open {
                        ForEach(g.items) { item in
                            row(InboxSlack.row(item, now: now), tag: slack.workspaceTag(item))
                                .transition(.opacity)
                        }
                    }
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .animation(Motion.select(reduceMotion), value: InboxSlack.ids(groups))
        }
        .scrollIndicators(.automatic)
    }

    /// What the machine's list opens with: the workspaces that can't be read, each with its own age, and Watches.
    private func machineHead(_ slack: SlackInbox, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Spacer(minLength: 0)
                Button("Watches…") { pane.watching = true }
                    .buttonStyle(InspectorButtonStyle(tone: .plain, height: 22, size: 11)).help("The groups, words and channels the Harness reads for you (W)")
            }
            ForEach(slack.failingWorkspaces) { w in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10.5)).foregroundStyle(InspectorInk.approval).accessibilityHidden(true)
                    Text(InboxSlack.failingLine(w, now: now)).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(InspectorInk.state(.approval).opacity(0.13), in: .rect(cornerRadius: 9, style: .continuous))
            }
        }
        .padding(.horizontal, 2).padding(.bottom, 2)
    }

    private func row(_ r: InboxSlack.Row, tag: String? = nil) -> some View {
        ChatListRow(initials: r.initials, avatarHex: r.avatarHex, badge: r.badge, author: r.author, clock: r.clock, text: r.text,
                    on: pane.selected == r.id, onPick: { pane.pick(r.id); keys.refocus() }) {
            if let tag { GitHubTag(text: tag) }
            Text(r.meta).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        } under: {
            EmptyView()
        }
    }

    @ViewBuilder private func noticeView(_ n: InboxSlack.Notice, slack: SlackInbox, now: Date) -> some View {
        switch n {
        case .connect:
            MachineConnectCard(subject: "Slack")
        case .failed(let why):
            SlackOfflineCard(reason: why, readAgo: InboxSlack.ago(slack.lastRead, now: now))
        case .reading:
            ChatListNote(symbol: nil, text: "Reading Slack…", progress: true)
        case .empty:
            ChatListNote(symbol: "checkmark.circle",
                         text: slack.machineWorkspaces.contains { $0.scope == .optedIn }
                             ? "Nothing in Slack needs you. The Harness reads watched and claimed channels only: Settings → Chat → Slack."
                             : "Nothing in Slack needs you: your mentions, DMs, threads you're in and the channels you watch are all answered.")
        }
    }

    // MARK: - The thread

    private func threadPane(_ item: SlackItem, slack: SlackInbox, now: Date) -> some View {
        let read = pane.thread?.id == item.id ? pane.thread?.messages : nil
        return VStack(spacing: 0) {
            ChatThreadHeader(badge: InboxSlack.badge(item.priority), title: InboxSlack.threadTitle(item), meta: slack.workspaceTag(item), openLabel: "Open in Slack",
                             openHelp: "The thread in Slack (O)", canOpen: slack.permalink(item.id) != nil, why: SlackWords.why(item)) {
                pane.openInSlack(item.id)
            }
            machineLine(item, slack: slack)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(InboxSlack.messages(item, read: read)) { m in message(m, now: now) }
                    if let p = slack.refusals[item.id] {
                        Text(p).font(.system(size: 11.5)).foregroundStyle(InspectorInk.removed).textSelection(.enabled)
                    }
                    if let p = pane.threadProblem {
                        Text(p).font(.system(size: 11.5)).foregroundStyle(InspectorInk.approval)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Read from the top as the study draws it; a long thread opens at its latest.
            .defaultScrollAnchor(.top, for: .alignment)
            .defaultScrollAnchor(.bottom, for: .initialOffset)

            replyBox(item, slack: slack, now: now)
                .padding(.horizontal, 18).padding(.bottom, 10)
            ChatFoot(ticket: InboxSlack.ticket(item, board: board), makeOff: InboxSlack.off(item, .task),
                     makeHelp: "A ticket in the Harness's backlog with the thread quoted and linked, its title first (t)",
                     openHelp: "The ticket made from this thread, in the inspector. Make a ticket is offered again once it's gone.",
                     snoozing: Bindable(pane).snoozing,
                     doneHelp: pane.slack.settings.markRead ? "Done here, and your read cursor in Slack moves to it (D)" : "Done here; nothing is sent to Slack (D)",
                     onMake: { pane.makeTicket(item.id) }, onOpen: onOpen,
                     onSnooze: { pane.snooze(item.id, until: $0) }, onDone: { Task { await pane.done(item.id) } })
        }
    }

    /// What the thread is and what it is about: the machine's word, or yours.
    private func machineLine(_ item: SlackItem, slack: SlackInbox) -> some View {
        let m = item.machine
        let kindOff = InboxSlack.off(item, .kind), relationOff = InboxSlack.off(item, .relation)
        return HStack(spacing: 6) {
            Button { pane.pickingKind = true } label: {
                Text(m.asksKind ? "What is it?" : m.kind.map(SlackMachine.kindLabel) ?? "Kind")
            }
            .buttonStyle(InspectorButtonStyle(tone: .grey, height: 22, size: 11, ink: m.asksKind ? InspectorInk.approval : nil))
            .disabled(kindOff != nil).help(kindOff.map { "Off: \($0)" } ?? (m.asksKind ? "The Harness isn't sure what this is: say it (c)" : "What this thread is (c)"))
            .popover(isPresented: Bindable(pane).pickingKind, arrowEdge: .bottom) {
                PopoverList(title: "This thread is", rows: SlackMachine.kinds.map { PopoverListRow(id: $0.id, title: $0.label) }, chosen: m.kind, width: 220) { picked in
                    pane.pickingKind = false
                    Task { await slack.setKind(item.id, picked) }
                }
            }
            Button { pane.relating = true } label: { Text(InboxSlack.relationLabel(m)).lineLimit(1).truncationMode(.tail) }
                .buttonStyle(InspectorButtonStyle(tone: .grey, height: 22, size: 11))
                .disabled(relationOff != nil).help(relationOff.map { "Off: \($0)" } ?? "What this thread is about (L)")
                .popover(isPresented: Bindable(pane).relating, arrowEdge: .bottom) {
                    PopoverList(title: "This thread is about", rows: InboxSlack.relationRows(m), chosen: nil, width: 300) { picked in
                        pane.relating = false
                        guard let (relation, target) = InboxSlack.relation(picked, m) else { return }
                        Task { await slack.relate(item.id, relation, target: target) }
                    }
                }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18).padding(.top, 8)
    }

    private func message(_ m: SlackMessage, now: Date) -> some View {
        ChatMessageRow(initials: m.author.initials, avatarHex: InboxSlack.avatarHex(m.author), name: m.author.name,
                       time: InboxSlack.time(m.ts, now: now)) {
            EmptyView()
        } content: {
            Text(InboxSlack.attributed(m)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            ForEach(m.files, id: \.self) { name in
                HStack(spacing: 6) {
                    Image(systemName: "doc").font(.system(size: 11))
                    Text(name).lineLimit(1)
                }
                .font(.system(size: 11.5))
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .padding(.top, 4)
            }
        }
    }

    private func replyBox(_ item: SlackItem, slack: SlackInbox, now: Date) -> some View {
        let id = item.id
        let nudging = pane.nudging.contains(id)
        return ChatReplyBox(text: Binding(get: { pane.draft(id) }, set: { pane.setDraft(id, $0) }),
                            placeholder: InboxSlack.placeholder(item),
                            line: InboxSlack.sendLine(nudging: nudging, author: item.author.name, again: slack.unsettled[id] != nil),
                            sendLabel: InboxSlack.sendLabel(nudging: nudging, again: slack.unsettled[id] != nil), sending: pane.sending == id,
                            blocker: InboxSlack.replyBlocker(setUp: slack.isSetUp, text: pane.draft(id), sending: pane.sending == id, off: InboxSlack.off(item, .reply), unsettled: slack.unsettled[id]),
                            sendHelp: "Post it in Slack as you (⌘↩); then it's done",
                            problem: slack.unsettled[id].map(InboxSlack.unsettledLine) ?? pane.sendProblem, suggested: pane.suggested.contains(id),
                            suggestedBy: "the Harness",
                            onClearSuggestion: { pane.clearSuggestion(id) },
                            focused: $replyFocused, asks: pane.replyFocusAsks, onSend: { Task { await pane.send(id) } }) {
            if slack.unsettled[id]?.checked == false {
                Button("Read the thread") { Task { await pane.loadThread(id) } }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 26))
            }
            if nudging {
                Button("Cancel") { pane.cancelNudge(id) }.buttonStyle(InspectorButtonStyle(tone: .plain, height: 26))
            } else if InboxSlack.offersNudge(item, now: now) {
                Button("Nudge") { pane.nudge(id) }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 26))
                    .help("Fill the box with a gentle nudge that mentions @\(item.author.name). It sends only when you press Send nudge.")
            }
        }
    }
}

/// The machine's keys around the tab; none of them with no machine.
private struct MachineSlackKeys: ViewModifier {
    let desk: KeyDesk
    let source: KeySource?

    func body(content: Content) -> some View {
        if let source {
            content.surfaceKeys(desk, source)
                // As the board takes the focus when it shows: the window gives it to the reply's field otherwise.
                // Once its surface is in the window, which is told a turn after it appears.
                .task {
                    try? await Task.sleep(for: .milliseconds(50))
                    if !Task.isCancelled { desk.refocus() }
                }
        } else {
            content
        }
    }
}

/// "Slack can't be read": the machine's reason, and that it tries again by itself, in Git's and Jira's voice.
struct SlackOfflineCard: View {
    let reason: String
    let readAgo: String?
    @Environment(IslandState.self) private var islandState

    var body: some View {
        ChatOfflineCard(title: "Slack can't be read", line: InboxSlack.failedLine(reason, readAgo: readAgo),
                        hint: "The Harness tries again by itself.",
                        settingsLabel: "Open Settings → Chat → Slack", openSettings: { islandState.openSettings(at: .machineSlack) })
    }
}
