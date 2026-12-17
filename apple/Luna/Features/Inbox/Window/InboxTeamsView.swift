import SwiftUI
import LunaDesign
import AppKit

/// Inbox → Teams, as the Inbox study's "Inbox → Teams" draws it: the list
/// on the left (440 pt: Needs a reply, Waiting on others, Settled by your
/// rules folded; Teams' own flags on the rows), the thread on the right (its
/// header, why its priority, a channel post as the post with its replies
/// under a rule or a chat as plain messages, read when picked and never
/// kept; the same ask in Slack; the reply box, the foot's Make a ticket,
/// Snooze and Done). Every action is `TeamsInbox`'s own, through
/// `InboxTeamsPane`, and only from your click or key: a reply is sent only
/// by Reply (or ⌘↩ in its box), a ticket is made only by the New task sheet's Create.
struct InboxTeamsView: View {
    let board: Board
    /// A ticket in the inspector: Open ticket.
    let onOpen: (UUID) -> Void

    @Environment(InboxTeamsPane.self) private var pane
    @Environment(BoardStore.self) private var store
    @Environment(IslandState.self) private var islandState
    @FocusState private var replyFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The study's list.
    nonisolated static let listWidth: CGFloat = 440

    var body: some View {
        let teams = pane.teams
        let now = teams.now
        let sections = pane.sections
        let groups = InboxTeams.groups(sections, settledOpen: pane.settledOpen)
        let ids = InboxTeams.ids(groups)
        HStack(spacing: 0) {
            list(groups, sections: sections, teams: teams, now: now)
                .frame(width: Self.listWidth)
            Rectangle().fill(WindowChrome.hairline).frame(width: 1)
            Group {
                if let item = pane.item {
                    threadPane(item, teams: teams, now: now)
                } else {
                    ChatPickPrompt(symbol: InboxTeams.symbol, text: InboxTeams.pickLine(open: sections.open, filter: pane.filter))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(WindowChrome.raised)
        }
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
        .task(id: InboxTeams.threadKey(pane.item)) {
            guard let id = pane.selected else { return }
            await pane.loadThread(id)
        }
        // Left: the thread shown goes; it's read again when the tab shows.
        .onDisappear { pane.left() }
        .sheet(item: Bindable(pane).ticketDraft) { d in
            NewTaskSheet(board: board, draft: d) { made, triage in
                guard let t = pane.created(made, store: store), triage else { return }
                CreateAndTriage.triage(t.id, store: store)
            }
        }
    }

    // MARK: - The list

    private func list(_ groups: [InboxTeams.Group], sections: TeamsItems.Sections, teams: TeamsInbox, now: Date) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let notice = InboxTeams.notice(state: teams.state, signedIn: teams.isSetUp, sections: sections, filter: pane.filter,
                                                  reading: teams.reading, channelsWaiting: teams.settings.grant(.channelRead) == .waiting) {
                    noticeView(notice, teams: teams, now: now).padding(.horizontal, 2).padding(.vertical, 6)
                }
                ForEach(groups) { g in
                    ChatGroupHeader(title: g.title, detail: g.detail, folds: g.folds, open: g.open,
                                    help: g.open ? "Fold the settled ones away" : "What your rules settled: no reply needed") {
                        withAnimation(Motion.select(reduceMotion)) { pane.settledOpen.toggle() }
                    }
                    if g.open {
                        ForEach(g.items) { item in
                            row(InboxTeams.row(item, now: now, settings: teams.settings))
                                .transition(.opacity)
                        }
                    }
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .animation(Motion.select(reduceMotion), value: InboxTeams.ids(groups))
        }
        .scrollIndicators(.automatic)
    }

    private func row(_ r: InboxTeams.Row) -> some View {
        ChatListRow(initials: r.initials, avatarHex: r.avatarHex, badge: r.badge, author: r.author, clock: r.clock, text: r.text,
                    on: pane.selected == r.id, textTop: r.kind == nil ? 0 : 1, onPick: { pane.pick(r.id) }) {
            if let f = r.flag { TeamsFlagChip(flag: f) }
            if let m = r.meta { Text(m).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
        } under: {
            if let k = r.kind { InboxTeamsKindChip(kind: k) }
        }
    }

    @ViewBuilder private func noticeView(_ n: InboxTeams.Notice, teams: TeamsInbox, now: Date) -> some View {
        switch n {
        case .failed(let why, let signIn):
            ChatOfflineCard(title: "Teams can't be read", line: InboxChat.failedLine(why, readAgo: InboxChat.ago(teams.lastRead, now: now)),
                            hint: InboxTeams.failedHint(signIn: signIn), settingsLabel: "Open Settings → Chat → Microsoft Teams",
                            openSettings: { islandState.openSettings(at: .teams) })
        case .reading:
            ChatListNote(symbol: nil, text: "Reading Teams…", progress: true)
        case .empty(let line, let waiting):
            ChatListNote(symbol: waiting ? nil : "checkmark.circle", text: line, quietSymbol: waiting ? "hourglass" : nil)
        }
    }

    // MARK: - The thread

    private func threadPane(_ item: TeamsItem, teams: TeamsInbox, now: Date) -> some View {
        let read = pane.thread?.id == item.id ? pane.thread?.messages : nil
        let same = pane.sameAsk(item)
        return VStack(spacing: 0) {
            ChatThreadHeader(badge: InboxChat.badge(item.priority), title: InboxTeams.threadTitle(item), meta: TeamsWords.kindLine(item),
                             openLabel: "Open in Teams", openHelp: "The \(item.kind == .channelPost ? "post" : "chat") in Teams (O)",
                             canOpen: teams.webURL(item.id) != nil, why: TeamsWords.why(item)) {
                pane.openInTeams(item.id)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch InboxTeams.layout(item, read: read, showEarlier: pane.earlierOpen.contains(item.id)) {
                    case .post(let root, let earlier, let replies):
                        post(item, root: root, earlier: earlier, replies: replies, now: now)
                    case .chat(let messages):
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(messages) { m in message(m, now: now) }
                        }
                    }
                    if let same { sameAskBand(item, InboxTeams.sameAsk(item, same, board: board)) }
                    if let p = pane.threadProblem {
                        Text(p).font(.system(size: 11.5)).foregroundStyle(InspectorInk.approval)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .defaultScrollAnchor(.top, for: .alignment)
            .defaultScrollAnchor(.bottom, for: .initialOffset)

            replyBox(item, teams: teams)
                .padding(.horizontal, 18).padding(.bottom, 10)
            ChatFoot(ticket: InboxTeams.ticket(item, board: board, also: same),
                     makeHelp: "A new task in Intake with the \(item.kind == .channelPost ? "post" : "chat") quoted and linked, in the New task sheet first (T)",
                     openHelp: "The ticket made from this, in the inspector. Make a ticket is offered again once it's gone.",
                     snoozing: Bindable(pane).snoozing, doneHelp: InboxTeams.doneHelp(item, settings: teams.settings),
                     onMake: { pane.makeTicket(item.id, store: store) }, onOpen: onOpen,
                     onSnooze: { pane.snooze(item.id, until: $0) }, onDone: { Task { await pane.done(item.id) } })
        }
    }

    /// The post in its card, its replies indented under a rule.
    private func post(_ item: TeamsItem, root: TeamsMessageView?, earlier: Int, replies: [TeamsMessageView], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let root { message(root, now: now) }
            if earlier > 0 || !replies.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    if earlier > 0 {
                        Button { withAnimation(Motion.select(reduceMotion)) { pane.showEarlier(item.id) } } label: {
                            Text(InboxTeams.earlierLine(earlier)).font(.system(size: 11)).foregroundStyle(.secondary).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .help("Show the replies before these")
                    }
                    ForEach(replies) { m in message(m, now: now).transition(.opacity) }
                }
                .padding(.leading, 20)
                .overlay(alignment: .leading) { Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 2) }
                .padding(.leading, root == nil ? 0 : 11)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.09)))
    }

    private func message(_ m: TeamsMessageView, now: Date) -> some View {
        ChatMessageRow(initials: m.author.initials, avatarHex: InboxTeams.avatarHex(m.author), name: m.author.name,
                       time: InboxTeams.time(m, now: now)) {
            if let f = m.flag { TeamsFlagChip(flag: f) }
        } content: {
            let parts = m.isRoot ? InboxTeams.rootParts(m.text) : (subject: nil, body: m.text)
            if let subject = parts.subject {
                Text(subject).fontWeight(.semibold).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Text(parts.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The study's purple band: the same ask in the other tool (Slack), See it, and the link a ticket can carry.
    private func sameAskBand(_ item: TeamsItem, _ same: InboxTeams.SameAsk) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "link").font(.system(size: 11.5))
            Text(same.line).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            switch same.offer {
            case .linkHere(let ticket, let name):
                Button("Link to \(name)") { pane.link(item.id, otherId: same.otherId, to: ticket, store: store) }
                    .buttonStyle(InspectorButtonStyle(tone: .tinted, height: 22, size: 11))
                    .help("\(same.tool)'s thread already has \(name): this \(item.kind == .channelPost ? "post" : "chat") joins it, its link in the description")
            case .linkOther(let ticket, let name):
                Button("Link \(same.tool)'s to \(name)") { pane.link(item.id, otherId: same.otherId, to: ticket, store: store) }
                    .buttonStyle(InspectorButtonStyle(tone: .tinted, height: 22, size: 11))
                    .help("\(same.tool)'s thread joins \(name), its link in the description")
            case .none, .linked:
                EmptyView()
            }
            Button {
                pane.showOther(same.otherId)
            } label: {
                Text("See it").fontWeight(.semibold).foregroundStyle(SettingsTheme.accent).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("The \(same.tool) thread, in \(same.tool)'s tab")
        }
        .font(.system(size: 11.5))
        .foregroundStyle(SettingsTheme.accent)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(SettingsTheme.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func replyBox(_ item: TeamsItem, teams: TeamsInbox) -> some View {
        let id = item.id
        return ChatReplyBox(text: Binding(get: { pane.draft(id) }, set: { pane.setDraft(id, $0) }),
                            placeholder: InboxTeams.placeholder(item), line: InboxTeams.sendLine(item), sendLabel: "Reply",
                            sending: pane.sending == id,
                            blocker: InboxTeams.replyBlocker(item, signedIn: teams.isSetUp, text: pane.draft(id), sending: pane.sending == id),
                            sendHelp: item.kind == .channelPost ? "Post it under the post in Teams as you (⌘↩); then it's done"
                                                                 : "Post it in the chat in Teams as you (⌘↩); then it's done",
                            problem: pane.sendProblem, suggested: pane.suggested.contains(id),
                            onClearSuggestion: { pane.clearSuggestion(id) },
                            focused: $replyFocused, asks: pane.replyFocusAsks, onSend: { Task { await pane.send(id) } }) {
            EmptyView()
        }
    }
}

/// The row's grey chip: "Platform › incidents · post · 4 replies", a meeting's with its camera.
struct InboxTeamsKindChip: View {
    let kind: InboxTeams.Kind

    var body: some View {
        HStack(spacing: 4) {
            if let s = kind.symbol { Image(systemName: s).font(.system(size: 9, weight: .semibold)) }
            Text(kind.text).lineLimit(1)
        }
        .font(.system(size: 10.5))
        .foregroundStyle(GitInk.strong)
        .padding(.horizontal, 6).frame(height: 17)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// The tab row's segment while Teams shows: All · Chats 2 · Channels 1 · Meetings 1.
struct InboxTeamsSegment: View {
    @Environment(InboxTeamsPane.self) private var pane

    var body: some View {
        ThemedSegments(segments: InboxTeams.segments(pane.teams.sections).map { ThemedSegment(id: $0.filter, label: $0.label) },
                       selection: Binding(get: { pane.filter }, set: { pane.setFilter($0) }), raised: true, labelPadding: 9, labelSize: 11)
            .fixedSize()
            .help("Teams' chats, the channels you follow, and meeting chats")
    }
}
