import Foundation
import Observation

/// Inbox → Teams, as the Inbox study's "Inbox → Teams" draws it: Teams' tab
/// beside Slack's (its count, red when something is P0 or past its reply
/// time), the segment (All · Chats · Channels · Meetings), the list (Needs a
/// reply, Decide, Waiting on others, For your information, then Settled by
/// your rules folded), the rows' words with Teams' own flags, the thread
/// (a channel post as the post with its replies under it, a chat as plain
/// messages), the reply box, the foot, "same ask, two tools", the sidebar's
/// line and the keys. Pure: the engine's sections and items go in, words
/// and decisions come out. Everything done here is `TeamsInbox`'s own
/// action, each from your click or key (`InboxTeamsPane`); a ticket lands in
/// Intake through the board's add path.
enum InboxTeams {
    /// The tab's id, after Slack's and before All.
    nonisolated static let tabId = "teams"
    /// Two people: a team. An SF Symbol, as every glyph in the window.
    nonisolated static let symbol = "person.2"

    // MARK: - The tab and the counts

    /// Teams' tab, once you're signed in, or while Teams refused the sign-in
    /// it had (the tab then says why); none before.
    nonisolated static func shows(signedIn: Bool, state: TeamsInbox.State, hasAccount: Bool) -> Bool {
        if signedIn { return true }
        if case .failed = state { return hasAccount }
        return false
    }

    /// Its count is what is open, as the study counts it ("4": three that
    /// need a reply and one waiting on others), and it joins All. The band's
    /// badge, the header's "N need you" and Up next count only what asks you
    /// (`needingYou`, through `Inbox.needsYouCount`).
    nonisolated static func tab(shows: Bool, sections: TeamsItems.Sections) -> Inbox.Tab? {
        guard shows else { return nil }
        return Inbox.Tab(id: tabId, label: "Teams", symbol: symbol, count: count(sections), tone: isAlarm(sections) ? .alarm : .plain)
    }

    nonisolated static func count(_ s: TeamsItems.Sections) -> Int { s.open }

    /// Red: something past its reply time, or a P0 that asks you.
    nonisolated static func isAlarm(_ s: TeamsItems.Sections) -> Bool {
        s.overdue > 0 || (s.needsReply + s.decide).contains { $0.priority == .p0 }
    }

    /// What asks you, for the notch's Up next: Needs a reply and Decide.
    nonisolated static func needingYou(_ s: TeamsItems.Sections) -> [TeamsItem] { s.needsReply + s.decide }

    /// The header's title while Teams' tab shows.
    nonisolated static let title = "Inbox · Teams"

    // MARK: - The segment

    /// "All · Chats 2 · Channels 1 · Meetings 1": each chip's open count, All's in the tab.
    nonisolated static func segments(_ s: TeamsItems.Sections) -> [(filter: TeamsFilter, label: String)] {
        TeamsFilter.allCases.map { f in (f, f == .all ? f.title : "\(f.title) \(s.counts[f] ?? 0)") }
    }

    // MARK: - The list

    typealias Group = InboxChat.Group<TeamsItem>

    /// The groups in the engine's order (Needs a reply, Decide, Waiting on
    /// others, For your information), then Settled by your rules, folded
    /// unless `settledOpen`.
    nonisolated static func groups(_ s: TeamsItems.Sections, settledOpen: Bool = false) -> [Group] {
        var out = s.groups.map { Group(id: $0.0.rawValue, title: $0.0.title, items: $0.1) }
        if !s.settled.isEmpty {
            out.append(Group(id: "settled", title: ChatWords.settled(s.settled.count), detail: "(bots, connectors, muted channels, reactions)",
                             items: s.settled, folds: true, open: settledOpen))
        }
        return out
    }

    nonisolated static func ids(_ groups: [Group]) -> [String] { InboxChat.ids(groups) }

    /// The row's right side: "3 m over" (red), "due in 6 m" (amber, the last
    /// fifth of its clock, as the board's clocks turn amber from 80 %), "in
    /// 48 m" (grey), or quiet words ("you asked 1 h ago", "no reply needed").
    nonisolated static func clock(_ item: TeamsItem, now: Date, settings: TeamsSettings) -> InboxChat.Clock? {
        if let due = TeamsItems.due(item, now: now, settings: settings) {
            if due < now { return .init(text: "\(TeamsWords.span(now.timeIntervalSince(due))) over", tone: .over) }
            let left = due.timeIntervalSince(now)
            let span = item.priority.flatMap(settings.replySeconds) ?? 0
            if span > 0, left <= span * 0.2 { return .init(text: "due in \(TeamsWords.span(left))", tone: .soon) }
            return .init(text: "in \(TeamsWords.span(left))", tone: .due)
        }
        return TeamsWords.trailing(item, now: now, settings: settings).map { .init(text: $0, tone: .quiet) }
    }

    /// The grey chip under the author: "Platform › incidents · post · 4
    /// replies", a meeting chat's with the video glyph.
    struct Kind: Equatable, Sendable {
        let text: String
        /// An SF Symbol before the words: a meeting's camera.
        var symbol: String? = nil
    }

    /// A row, in the study's words.
    struct Row: Equatable, Sendable {
        let id: String
        let initials: String
        let avatarHex: String
        let badge: InboxChat.Badge?
        let author: String
        let flag: TeamsFlag?
        /// After the author, for a 1:1 chat or a settled row: "chat", "connector post · settled by rule".
        let meta: String?
        /// Under the author for the rest: the place, as a chip.
        let kind: Kind?
        let clock: InboxChat.Clock?
        /// The one line: the latest message's first line.
        let text: String
    }

    nonisolated static func row(_ item: TeamsItem, now: Date, settings: TeamsSettings) -> Row {
        let words = TeamsWords.meta(item, now: now)
        let inline = item.kind == .chat || TeamsItems.isSettled(item)
        return Row(id: item.id, initials: item.author.initials, avatarHex: avatarHex(item.author), badge: InboxChat.badge(item.priority),
                   author: item.author.name, flag: item.flag, meta: inline ? words : nil,
                   kind: inline ? nil : Kind(text: words, symbol: item.kind == .meetingChat ? "video" : nil),
                   clock: clock(item, now: now, settings: settings), text: ChatItems.firstLine(item.text, max: 200))
    }

    nonisolated static func avatarHex(_ a: TeamsAuthor) -> String { InboxChat.avatarHex(id: a.id, isApp: a.isApp) }

    // MARK: - The thread

    /// "Platform › incidents", "Release sync", "Chat with Tomás Lima".
    nonisolated static func threadTitle(_ item: TeamsItem) -> String {
        item.place.kind == .oneOnOne ? "Chat with \(item.author.name)" : TeamsWords.place(item.place)
    }

    /// The pane's messages: the post and its replies (or the chat) as read,
    /// or while it can't be read, what the inbox holds of it (the context,
    /// then the latest).
    nonisolated static func messages(_ item: TeamsItem, read: [TeamsMessageView]?) -> [TeamsMessageView] {
        if let read, !read.isEmpty { return read }
        let latest = TeamsMessageView(id: item.messageId, author: item.author, text: item.text, at: item.at, flag: item.flag,
                                      isRoot: item.kind == .channelPost && item.messageId == item.rootId)
        return item.context.filter { $0.id != item.messageId } + [latest]
    }

    /// How the pane lays the thread out: a channel post in its card with its
    /// replies under a rule (the last `visibleReplies`, the earlier ones
    /// behind "2 earlier replies"), or a chat's messages, plain.
    enum Layout: Equatable, Sendable {
        case post(root: TeamsMessageView?, earlier: Int, replies: [TeamsMessageView])
        case chat([TeamsMessageView])
    }

    nonisolated static let visibleReplies = 2

    nonisolated static func layout(_ item: TeamsItem, read: [TeamsMessageView]?, showEarlier: Bool) -> Layout {
        let all = messages(item, read: read)
        guard item.kind == .channelPost else { return .chat(all) }
        let root = all.first(where: \.isRoot)
        let replies = all.filter { !$0.isRoot }
        // Replies Teams counts beyond what the pane holds are earlier ones too.
        let unseen = max(0, item.replies - replies.count)
        guard !showEarlier else { return .post(root: root, earlier: 0, replies: replies) }
        let hidden = max(0, replies.count - visibleReplies)
        return .post(root: root, earlier: hidden + (read == nil ? unseen : 0), replies: Array(replies.suffix(visibleReplies)))
    }

    /// "1 earlier reply", "2 earlier replies".
    nonisolated static func earlierLine(_ n: Int) -> String { n == 1 ? "1 earlier reply" : "\(n) earlier replies" }

    /// A post's subject and body: Teams puts the subject on the first line.
    nonisolated static func rootParts(_ text: String) -> (subject: String?, body: String) {
        let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard lines.count == 2, !lines[0].isEmpty, !lines[1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return (nil, text) }
        return (lines[0], lines[1])
    }

    /// A message's time; the post's says so: "09:40 · the post".
    nonisolated static func time(_ m: TeamsMessageView, now: Date, calendar: Calendar = .current) -> String {
        InboxChat.time(m.at, now: now, calendar: calendar) + (m.isRoot ? " · the post" : "")
    }

    // MARK: - The reply box

    /// "Reply to the post as you…", "Reply in the chat as you…".
    nonisolated static func placeholder(_ item: TeamsItem) -> String {
        item.kind == .channelPost ? "Reply to the post as you…" : "Reply in the chat as you…"
    }

    /// "Goes under Tomás's post, not as a new one · sends only when you press Reply".
    nonisolated static func sendLine(_ item: TeamsItem) -> String {
        TeamsWords.replyPlace(item) + " · sends only when you press Reply"
    }

    nonisolated static func suggestion(_ item: TeamsItem) -> String? { InboxChat.suggestion(item.triage) }

    /// Why Reply is off, or nil: not signed in, a post Luna can't answer, nothing written.
    nonisolated static func replyBlocker(_ item: TeamsItem, signedIn: Bool, text: String, sending: Bool) -> String? {
        if !signedIn { return "Teams isn't signed in: Settings → Chat → Microsoft Teams" }
        if sending { return "Sending…" }
        if item.kind == .reaction { return "A reaction has nothing to answer: open the chat in Teams" }
        if item.kind == .channelPost, item.place.teamId == nil || item.rootId == nil { return "This post can't be answered from Luna" }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Write a reply first" }
        return nil
    }

    // MARK: - The foot

    /// What the foot offers: Make a ticket (the post or chat linked, and the
    /// same ask's thread in the other tool when it has no ticket of its
    /// own), refused while its ticket exists.
    nonisolated static func ticket(_ item: TeamsItem, board: Board, also: ChatAsk? = nil) -> InboxChat.Ticket {
        if let open = InboxChat.openTicket(item.linkedTicket, ref: ref(item.id), board: board) { return open }
        let guess = TeamsItems.ticketDraft(item, projects: board.projects).projectId.flatMap { board.project($0) }
        let free = also.flatMap { InboxChat.openTicket($0.linkedTicket, ref: $0.ref, board: board) == nil ? $0.tool : nil }
        return .make(line: ticketLine(project: guess?.name, post: item.kind == .channelPost, also: free))
    }

    /// "→ luna-notch Intake, the post linked", "… the post and the Slack thread linked".
    nonisolated static func ticketLine(project: String?, post: Bool, also tool: String?) -> String {
        "→ " + (project.map { "\($0) " } ?? "") + "Intake, the \(post ? "post" : "chat")" + (tool.map { " and the \($0) thread" } ?? "") + " linked"
    }

    /// The board's New task sheet, filled from the engine's draft; with the
    /// same ask in the other tool (and no ticket there), its thread linked too.
    nonisolated static func newTask(_ d: TeamsTicketDraft, also: ChatAsk? = nil) -> NewTaskDraft {
        NewTaskDraft(title: d.title, brief: d.description + (also.map { "\n\n" + alsoLine($0) } ?? ""), project: d.projectId)
    }

    /// The line a ticket's description gets for the other tool's thread.
    nonisolated static func alsoLine(_ s: ChatAsk) -> String {
        "Also in \(s.tool): @\(s.author) in \(s.place)" + (s.link.isEmpty ? "" : " · \(s.link)")
    }

    nonisolated static func alsoLine(_ t: TeamsItem) -> String {
        "Also in Teams: @\(t.author.name) in \(TeamsWords.place(t.place))" + (t.webUrl.isEmpty ? "" : " · \(t.webUrl)")
    }

    /// What a Teams ticket stands for outside the board: "teams:<item>".
    nonisolated static func externalRef(_ d: TeamsTicketDraft) -> String { ref(d.itemId) }

    nonisolated static func ref(_ itemId: String) -> String { "teams:\(itemId)" }

    /// What the thread pane re-reads on: the item, its latest message, its replies.
    nonisolated static func threadKey(_ item: TeamsItem?) -> String? {
        item.map { "\($0.id)|\($0.messageId)|\($0.replies)|\($0.count)" }
    }

    /// The Undo toast's line: "Done: Rafa Souza in Platform › incidents".
    nonisolated static func doneLine(_ item: TeamsItem) -> String {
        "Done: \(item.author.name) in \(TeamsWords.place(item.place))"
    }

    /// Done's help: what, if anything, reaches Teams.
    nonisolated static func doneHelp(_ item: TeamsItem, settings: TeamsSettings) -> String {
        settings.markRead && settings.has(.markRead) && item.place.isChat
            ? "Done here, and the chat is marked read in Teams (D)" : "Done here; nothing is sent to Teams (D)"
    }

    // MARK: - Same ask, two tools

    /// The study's purple band: the same ask is in the other tool (Slack),
    /// and one ticket can carry both.
    struct SameAsk: Equatable, Sendable {
        enum Offer: Equatable, Sendable {
            /// Neither has a ticket: Make a ticket links both.
            case none
            /// The other tool's thread has a ticket: link this Teams item to it.
            case linkHere(UUID, name: String)
            /// This item has a ticket: link the other tool's thread to it.
            case linkOther(UUID, name: String)
            /// One ticket carries both.
            case linked(name: String)
        }
        /// The other tool's name and its item's id.
        let tool: String
        let otherId: String
        let line: String
        let offer: Offer
    }

    /// The same ask, decided as `ChatSameAsk` decides it: an open item of
    /// the other tool from a person, close in time, that names the same link
    /// or ticket key or shares rare words. None for a settled item, an app's
    /// or one not read yet.
    nonisolated static func sameAsk(_ item: TeamsItem, other: [ChatAsk], teams: [TeamsItem]) -> ChatAsk? {
        guard !TeamsItems.isSettled(item), !item.author.isApp, item.hydrated else { return nil }
        let others = teams.filter { $0.id != item.id && !TeamsItems.isSettled($0) }.map(text)
        return ChatSameAsk.find(text(item), at: item.at, among: other, others: others)
    }

    private nonisolated static func text(_ t: TeamsItem) -> String { ([t.text] + t.context.map(\.text)).joined(separator: "\n") }

    /// The band's line and its offer, for a matched pair.
    nonisolated static func sameAsk(_ item: TeamsItem, _ s: ChatAsk, board: Board) -> SameAsk {
        let head = "The same ask is in \(s.tool): \(s.author), \(s.place)" + (s.priority.map { ", \($0.label)" } ?? "")
        let mine = item.linkedTicket.flatMap { id in board.tasks.first { $0.id == id } }
        let theirs = s.linkedTicket.flatMap { id in board.tasks.first { $0.id == id } }
        func band(_ line: String, _ offer: SameAsk.Offer) -> SameAsk { SameAsk(tool: s.tool, otherId: s.id, line: head + line, offer: offer) }
        switch (mine, theirs) {
        case let (m?, t?) where m.id == t.id:
            let name = InboxChat.ticketName(m, board: board)
            return band(". Both are on \(name).", .linked(name: name))
        case (nil, let t?):
            return band(". One ticket can link both.", .linkHere(t.id, name: InboxChat.ticketName(t, board: board)))
        case (let m?, nil):
            return band(". One ticket can link both.", .linkOther(m.id, name: InboxChat.ticketName(m, board: board)))
        default:
            return band(". One ticket can link both.", .none)
        }
    }

    // MARK: - Not set up, failed, waiting on admin

    enum Notice: Equatable, Sendable {
        /// Teams can't be read: its words; `signIn`: Microsoft refused the sign-in.
        case failed(String, signIn: Bool)
        case reading
        /// Nothing shows: its line; `waiting`, channels wait on your admin's yes.
        case empty(String, waiting: Bool)
    }

    nonisolated static func notice(state: TeamsInbox.State, signedIn: Bool, sections: TeamsItems.Sections, filter: TeamsFilter,
                                   reading: Bool, channelsWaiting: Bool) -> Notice? {
        if case .failed(let why) = state { return .failed(why, signIn: !signedIn) }
        let shown = sections.open + sections.settled.count
        guard shown == 0 else { return nil }
        if reading { return .reading }
        return .empty(emptyLine(filter, channelsWaiting: channelsWaiting), waiting: filter == .channels && channelsWaiting)
    }

    nonisolated static func emptyLine(_ f: TeamsFilter, channelsWaiting: Bool) -> String {
        switch f {
        case .all: "Nothing in Teams needs you: your chats, meeting chats, @mentions and the channels you follow are all answered."
        case .chats: "No chat needs you."
        case .meetings: "No meeting chat needs you."
        case .channels:
            channelsWaiting
                ? "Channels wait on your admin: Luna reads them once ChannelMessage.Read.All is granted. Settings → Chat → Microsoft Teams has the request to copy."
                : "No post in the channels you follow needs you."
        }
    }

    /// The thread pane before a row is picked.
    nonisolated static func pickLine(open: Int, filter: TeamsFilter) -> String {
        guard open == 0 else { return "Pick a row to read it." }
        return filter == .all ? "Nothing in Teams needs you." : "Nothing in \(filter.title) needs you."
    }

    /// The offline card's hint.
    nonisolated static func failedHint(signIn: Bool) -> String {
        signIn ? "Luna stops reading until you sign in again in Settings → Chat → Microsoft Teams."
               : "Luna reads it again at the next read, or now with Read now."
    }

    // MARK: - The sidebar's foot

    /// "Teams read 40 s ago · Acme": green while reads come, amber when Teams
    /// can't be read or the last read is three reads old, grey before the first.
    nonisolated static func foot(shows: Bool, state: TeamsInbox.State, lastRead: Date?, account: TeamsAccount?, settings: TeamsSettings,
                                 now: Date) -> InboxChat.Foot? {
        guard shows else { return nil }
        let org = account.map { $0.tenantName.isEmpty ? "" : " · \($0.tenantName)" } ?? ""
        if case .failed = state {
            return .init(text: "Teams can't be read" + org, tone: .down, help: "Open the Inbox's Teams tab: it says why")
        }
        let line = TeamsWords.sidebar(lastRead: lastRead, account: account, now: now)
        guard let lastRead, settings.enabled else {
            return .init(text: line, tone: .off, help: settings.enabled ? "Luna hasn't read Teams yet" : "Reading Teams is off in Settings → Chat → Microsoft Teams")
        }
        let late = now.timeIntervalSince(lastRead) > settings.interval * 3
        return .init(text: line, tone: late ? .down : .live,
                     help: late ? "Teams hasn't been read for a while; Read now asks at once"
                                : "Luna asks Teams every \(ChatWords.minutes(settings.readEveryMinutes)); Read now asks at once")
    }

    // MARK: - Keys

    /// The chat tabs' keys (`InboxChat.Key`): ↑↓, R, T, D, S, O, esc.
    typealias Key = InboxChat.Key

    nonisolated static func key(for key: BoardKeys.Key, command: Bool = false, control: Bool = false, option: Bool = false) -> Key? {
        InboxChat.key(for: key, command: command, control: control, option: option)
    }
}

// MARK: - Making the ticket, linking both

extension InboxTeams {
    /// The ticket from the sheet, as you left it: in Intake through
    /// `BoardStore.addTask` (the board's one add path), from Teams, standing
    /// for the post or chat (`externalRef`), then the item linked to it; the
    /// same ask's thread in the other tool too, when the description you
    /// created still links it and it has no ticket. Refused (nil) while the item's ticket
    /// is still on the board: linked here, or made on another Mac (`ref`).
    @MainActor @discardableResult
    static func makeTicket(_ d: NewTaskDraft, from source: TeamsTicketDraft, also otherId: String? = nil, store: BoardStore,
                           teams: TeamsInbox, other: (any ChatAskSource)?) -> BoardTask? {
        if let had = teams.item(source.itemId)?.linkedTicket, store.task(had) != nil { return nil }
        if InboxChat.ticket(ref: externalRef(source), in: store.board) != nil { return nil }
        let labels = NewTaskSheet.labels(from: d.labels)
        store.ensureLabels(labels)
        let title = d.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let made = store.addTask(title: title.isEmpty ? source.title : title, brief: d.brief, project: d.project,
                                 day: d.day, startMinute: d.startMinute, estimate: d.estimate, due: d.hasDue ? d.due : nil, kind: d.kind,
                                 priority: d.priority, labels: labels, model: d.model, mode: d.mode, effort: d.effort,
                                 checklist: d.subtasks, source: .teams, externalRef: externalRef(source))
        store.edit(made.id) { t in
            if !d.acceptance.isEmpty { t.acceptance = d.acceptance.map { BoardCheck(text: $0) } }
        }
        teams.linked(source.itemId, ticket: made.id)
        if let otherId, let other, let s = other.ask(otherId), s.linkedTicket.flatMap({ store.task($0) }) == nil,
           InboxChat.ticket(ref: s.ref, in: store.board) == nil,
           !s.link.isEmpty, d.brief.contains(s.link) {
            other.linked(otherId, ticket: made.id)
        }
        return store.task(made.id) ?? made
    }

    /// Link the other to a ticket one of them has, from the band's click:
    /// its link joins the description (once) and both point at the ticket.
    @MainActor @discardableResult
    static func link(teams teamsId: String, other otherId: String, to ticket: UUID, store: BoardStore, teams: TeamsInbox,
                     other: (any ChatAskSource)?) -> Bool {
        guard let t = teams.item(teamsId), let other, let s = other.ask(otherId), store.task(ticket) != nil else { return false }
        store.edit(ticket) { task in
            for (url, line) in [(t.webUrl, alsoLine(t)), (s.link, alsoLine(s))] where !url.isEmpty && !task.brief.contains(url) {
                task.brief += (task.brief.isEmpty ? "" : "\n\n") + line
            }
        }
        teams.linked(teamsId, ticket: ticket)
        other.linked(otherId, ticket: ticket)
        return true
    }
}

// MARK: - The pane's state

/// The Teams tab's state, in memory only: the chip, the picked row, what
/// you wrote in each reply box, the thread shown (read when picked, never
/// kept), the earlier replies opened, the sheet and the Undo. Every action
/// is the engine's (`TeamsInbox.reply`, `done`, `undoDone`, `snooze`,
/// `openInTeams`), each from your click or key.
///
/// Nothing outlives its use: the thread goes when another row is picked or
/// the tab is left (`left`); a draft goes when its item is done, when you
/// sign out (the engine's set-up state, watched), and when the window closes.
@MainActor
@Observable
final class InboxTeamsPane {
    /// The app's: the other tool is Slack's inbox, as `InboxSlackAsks` makes it one.
    static let shared = InboxTeamsPane(other: InboxChat.sameAskSource(besides: InboxTeams.tabId))

    struct ShownThread: Equatable {
        let id: String
        let messages: [TeamsMessageView]
    }

    var teams: TeamsInbox
    /// The other chat tool, for "same ask, two tools"; none: no band.
    var other: (any ChatAskSource)?
    var filter: TeamsFilter = .all
    var selected: String?
    var settledOpen = false
    /// What you wrote, by item: never on disk.
    var drafts: [String: String] = [:]
    private(set) var suggested: Set<String> = []
    @ObservationIgnored private var offered: Set<String> = []
    /// Posts whose earlier replies you opened.
    private(set) var earlierOpen: Set<String> = []
    private(set) var thread: ShownThread?
    private(set) var threadProblem: String?
    private(set) var sending: String?
    private(set) var sendProblem: String?
    private(set) var lastDone: (id: String, line: String)?
    private(set) var doneCount = 0
    private(set) var replyFocusAsks = 0
    var snoozing = false
    var ticketDraft: NewTaskDraft?
    private(set) var ticketSource: TeamsTicketDraft?
    /// The same ask's item in the other tool the sheet links, when it does.
    private(set) var ticketAlso: String?
    @ObservationIgnored private var lastIds: [String] = []

    @ObservationIgnored private var watchingSetUp = false

    init(teams: TeamsInbox = .shared, other: (any ChatAskSource)? = nil) {
        self.teams = teams
        self.other = other
        watchSetUp()
    }

    /// Sign out (or Microsoft refusing the sign-in, its tokens taken out): every draft and the thread go.
    private func watchSetUp() {
        guard !watchingSetUp else { return }
        watchingSetUp = true
        withObservationTracking { _ = teams.isSetUp } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.watchingSetUp = false
                if !self.teams.isSetUp { self.forgetAll() }
                self.watchSetUp()
            }
        }
    }

    /// The tab is left: the thread shown goes (it's read again when shown).
    func left() {
        thread = nil
        threadProblem = nil
        snoozing = false
    }

    /// The window closed, or Teams signed out: nothing typed or read is kept.
    func forgetAll() {
        left()
        drafts = [:]
        suggested = []
        offered = []
        earlierOpen = []
        sendProblem = nil
        ticketDraft = nil
        ticketSource = nil
        ticketAlso = nil
        lastDone = nil
    }

    func windowClosed() { forgetAll() }

    private func forgetDraft(_ id: String) {
        drafts[id] = nil
        suggested.remove(id)
    }

    var item: TeamsItem? { selected.flatMap { teams.item($0) } }

    /// The sections the chip shows.
    var sections: TeamsItems.Sections { teams.sections(filter) }

    /// The same ask in the other tool for an item, while that tool is set up.
    func sameAsk(_ item: TeamsItem) -> ChatAsk? {
        guard let open = other?.openAsks, !open.isEmpty else { return nil }
        let t = teams.sections
        return InboxTeams.sameAsk(item, other: open, teams: t.needsReply + t.decide + t.waitingOnOthers + t.fyi)
    }

    func follow(_ ids: [String]) {
        let next = InboxChat.next(after: selected, in: lastIds, now: ids)
        lastIds = ids
        // A draft whose item is gone or done (here, or answered in Teams) goes with it; a snoozed one's stays.
        for id in drafts.keys where teams.item(id).map({ $0.doneAt != nil }) ?? true { forgetDraft(id) }
        if next != selected { pick(next) }
    }

    func pick(_ id: String?) {
        guard selected != id else { return }
        selected = id
        snoozing = false
        sendProblem = nil
        if thread?.id != id { thread = nil; threadProblem = nil }
        guard let id, let item = teams.item(id), !offered.contains(id) else { return }
        offered.insert(id)
        if let s = InboxTeams.suggestion(item), (drafts[id] ?? "").isEmpty {
            drafts[id] = s
            suggested.insert(id)
        }
    }

    func setFilter(_ f: TeamsFilter) {
        guard filter != f else { return }
        filter = f
    }

    func step(down: Bool) { pick(InboxKeys.step(lastIds, from: selected, down: down)) }

    func draft(_ id: String) -> String { drafts[id] ?? "" }

    func setDraft(_ id: String, _ text: String) {
        guard drafts[id] != text else { return }
        drafts[id] = text
        suggested.remove(id)
    }

    func clearSuggestion(_ id: String) {
        drafts[id] = ""
        suggested.remove(id)
    }

    func askReplyFocus() { replyFocusAsks += 1 }

    func showEarlier(_ id: String) { earlierOpen.insert(id) }

    /// The post and its replies, or the chat, read when the row is picked; kept only while it shows.
    func loadThread(_ id: String) async {
        if thread?.id != id { thread = nil }
        threadProblem = nil
        do {
            let read = try await teams.thread(id)
            guard selected == id else { return }
            thread = ShownThread(id: id, messages: read)
        } catch is CancellationError {
        } catch {
            guard selected == id else { return }
            threadProblem = "The thread couldn't be read: \(error.localizedDescription)"
        }
    }

    /// Reply: your words, as you, in the chat or under the post (never a new
    /// post); then the item is done, answered. Only from your click or ⌘↩ in the box.
    func send(_ id: String) async {
        let text = draft(id)
        guard sending == nil, let item = teams.item(id),
              InboxTeams.replyBlocker(item, signedIn: teams.isSetUp, text: text, sending: false) == nil else { return }
        sending = id
        sendProblem = nil
        defer { sending = nil }
        do {
            try await teams.reply(id, text: text)
            drafts[id] = nil
            suggested.remove(id)
        } catch {
            sendProblem = "Not sent: \(error.localizedDescription)"
        }
    }

    func done(_ id: String) async {
        guard let item = teams.item(id), item.doneAt == nil else { return }
        lastDone = (id, InboxTeams.doneLine(item))
        doneCount += 1
        forgetDraft(id)
        if thread?.id == id { thread = nil }
        await teams.done(id)
    }

    func undo() {
        guard let d = lastDone else { return }
        teams.undoDone(d.id)
        lastDone = nil
        pick(d.id)
    }

    func forgetUndo(_ count: Int) { if count == doneCount { lastDone = nil } }

    func snooze(_ id: String, until: Date) {
        snoozing = false
        teams.snooze(id, until: until)
    }

    func openInTeams(_ id: String) { teams.openInTeams(id) }

    /// Make a ticket: the New task sheet, filled from the engine's draft (and
    /// the same ask's other thread when it has no ticket); nothing is made
    /// until its Create. False while its ticket exists.
    @discardableResult
    func makeTicket(_ id: String, store: BoardStore) -> Bool {
        guard let item = teams.item(id), InboxChat.ticket(ref: InboxTeams.ref(id), in: store.board) == nil,
              let d = teams.makeTicketDraft(id, projects: store.board.projects, ticketExists: { store.task($0) != nil }) else { return false }
        let also = sameAsk(item).flatMap { s in s.linkedTicket.flatMap { store.task($0) } == nil ? s : nil }
        ticketSource = d
        ticketAlso = also?.id
        ticketDraft = InboxTeams.newTask(d, also: also)
        return true
    }

    @discardableResult
    func created(_ d: NewTaskDraft, store: BoardStore) -> BoardTask? {
        guard let source = ticketSource else { return nil }
        let made = InboxTeams.makeTicket(d, from: source, also: ticketAlso, store: store, teams: teams, other: other)
        if made != nil { ticketSource = nil; ticketAlso = nil }
        return made
    }

    /// The band's Link: the other joins the ticket one of them has.
    @discardableResult
    func link(_ id: String, otherId: String, to ticket: UUID, store: BoardStore) -> Bool {
        InboxTeams.link(teams: id, other: otherId, to: ticket, store: store, teams: teams, other: other)
    }

    /// The band's See it: the other tool's tab, its item picked.
    func showOther(_ id: String) { other?.showAsk(id) }

    /// A key on the Teams tab (`InboxTeams.key`): true when it did something.
    func perform(_ key: InboxTeams.Key, store: BoardStore) -> Bool {
        switch key {
        case .up: step(down: false)
        case .down: step(down: true)
        case .close:
            if snoozing { snoozing = false } else { return false }
        case .reply:
            guard selected != nil else { return false }
            askReplyFocus()
        case .ticket:
            guard let id = selected else { return false }
            makeTicket(id, store: store)
        case .done:
            guard let id = selected else { return false }
            Task { await done(id) }
        case .snooze:
            guard selected != nil else { return false }
            snoozing = true
        case .open:
            guard let id = selected else { return false }
            openInTeams(id)
        }
        return true
    }
}
