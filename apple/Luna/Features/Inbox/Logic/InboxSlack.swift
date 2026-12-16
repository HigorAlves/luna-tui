import Foundation
import LunaMachine
import Observation
import LunaDesign

/// Inbox → Slack, as the Inbox study's Slack screen draws it: Slack's tab
/// beside the board's (its count, red when something is P0 or past its
/// reply time), the list (Needs a reply, Decide, Waiting on others, For your
/// information, then Settled by your rules folded), the rows' words, the
/// thread's header and its messages, the reply box, the foot's actions, the
/// sidebar's line and the keys. Pure: the engine's sections and items go in,
/// words and decisions come out. Everything done here is asked of the machine
/// through `SlackInbox`, each from your click or key (`InboxSlackPane`).
enum InboxSlack {
    /// The tab's id, beside the board's four and before All.
    nonisolated static let tabId = "slack"
    /// The study's bubble.
    nonisolated static let symbol = "bubble.left"

    // MARK: - The tab and the counts

    /// Slack's tab: with no machine it says to connect one. Its count is what
    /// is open, as the study counts it ("4": three that need a reply and one
    /// waiting on others), and it joins All. The band's badge, the header's
    /// "N need you" and Up next count only what asks you (`needingYou`, through
    /// `Inbox.needsYouCount`): waiting on others isn't you.
    nonisolated static func tab(sections: SlackItems.Sections) -> Inbox.Tab {
        Inbox.Tab(id: tabId, label: "Slack", symbol: symbol, count: count(sections), tone: isAlarm(sections) ? .alarm : .plain)
    }

    nonisolated static func count(_ s: SlackItems.Sections) -> Int { s.open }

    /// Red: something past its reply time, or a P0 that asks you.
    nonisolated static func isAlarm(_ s: SlackItems.Sections) -> Bool {
        s.overdue > 0 || (s.needsReply + s.decide).contains { $0.priority == .p0 }
    }

    /// What asks you, for the notch's Up next: Needs a reply and Decide, past
    /// their time first (the engine's order). Waiting on others waits on them.
    nonisolated static func needingYou(_ s: SlackItems.Sections) -> [SlackItem] { s.needsReply + s.decide }

    /// The header's title: "Inbox · Slack" while Slack's tab shows.
    nonisolated static func title(slackShown: Bool) -> String { slackShown ? "Inbox · Slack" : "Inbox" }

    // MARK: - The list

    /// One of the list's groups: its heading, its rows; the settled one folds (`InboxChat.Group`).
    typealias Group = InboxChat.Group<SlackItem>

    /// The groups, then Snoozed and Done, folded unless opened.
    nonisolated static func groups(_ s: SlackItems.Sections, open: Set<String>) -> [Group] {
        var out = s.groups.map { Group(id: $0.0.rawValue, title: $0.0.title, items: $0.1) }
        if !s.settled.isEmpty {
            out.append(Group(id: "settled", title: ChatWords.settled(s.settled.count), detail: "(app posts, muted channels)",
                             items: s.settled, folds: true, open: open.contains("settled")))
        }
        for (split, items) in [(ChatSplit.snoozed, s.snoozed), (.done, s.done)] where !items.isEmpty {
            out.append(Group(id: split.rawValue, title: "\(split.title) · \(items.count)", items: items, folds: true, open: open.contains(split.rawValue)))
        }
        return out
    }

    /// The splits 1 to 6 go to, in the machine's order.
    nonisolated static let splits: [ChatSplit] = [.needsReply, .waitingOnOthers, .decide, .fyi, .snoozed, .done]

    /// The group a split's key goes to, and the one before or after the picked row's.
    nonisolated static func step(from id: String?, by: Int, in groups: [Group]) -> Group? {
        guard !groups.isEmpty else { return nil }
        guard let at = groups.firstIndex(where: { g in g.items.contains { $0.id == id } }) else { return by > 0 ? groups.first : groups.last }
        return groups[(at + by + groups.count) % groups.count]
    }

    /// What is off for an item and why, in the machine's words; nil when it isn't.
    nonisolated static func off(_ item: SlackItem?, _ action: MachineSlackAction.Name) -> String? { item?.machine.off[action] }

    /// The rows ↑↓ walk: every one shown, in order.
    nonisolated static func ids(_ groups: [Group]) -> [String] { InboxChat.ids(groups) }

    /// The row the selection lands on once the picked one left (replied,
    /// done, snoozed): the one that took its place, else the one before it.
    nonisolated static func next(after gone: String?, in before: [String], now ids: [String]) -> String? {
        InboxChat.next(after: gone, in: before, now: ids)
    }

    /// The priority's badge, as drawn: P0 solid red, P1 red tint, P2 grey, P3 a fainter grey.
    typealias Badge = InboxChat.Badge

    nonisolated static func badge(_ p: ChatPriority?) -> Badge? { InboxChat.badge(p) }

    /// The row's right side: "12 m over" (red), "in 41 m" (grey), or quiet
    /// words with no pill ("you replied 2 h ago", "no reply needed"). Slack's never says "soon".
    typealias Clock = InboxChat.Clock

    nonisolated static func clock(_ item: SlackItem, now: Date) -> Clock? {
        if let due = SlackItems.due(item) {
            return Clock(text: SlackWords.dueRow(item, now: now) ?? "", tone: due < now ? .over : .due)
        }
        return SlackWords.trailing(item, now: now).map { Clock(text: $0, tone: .quiet) }
    }

    /// A row, in the study's words.
    struct Row: Equatable, Sendable {
        let id: String
        let initials: String
        let avatarHex: String
        let badge: Badge?
        let author: String
        let meta: String
        let clock: Clock?
        /// The one line: the latest message's first line.
        let text: String
    }

    nonisolated static func row(_ item: SlackItem, now: Date) -> Row {
        Row(id: item.id, initials: item.author.initials, avatarHex: avatarHex(item.author), badge: badge(item.priority),
            author: item.author.name, meta: SlackWords.meta(item), clock: clock(item, now: now),
            text: ChatItems.firstLine(item.text, max: 200))
    }

    /// A person's tile colour: one of eight, the same for them every time; an app's grey.
    nonisolated static let avatarHues = InboxChat.avatarHues
    nonisolated static let appHue = InboxChat.appHue

    nonisolated static func avatarHex(_ a: SlackAuthor) -> String { InboxChat.avatarHex(id: a.id, isApp: a.isBot) }

    // MARK: - The thread

    /// "#incidents · thread", "#luna-feedback", "DM with Mika Kato", "Group DM".
    nonisolated static func threadTitle(_ item: SlackItem) -> String {
        switch item.channel.kind {
        case .dm: return "DM with \(item.channel.name)"
        case .mpim: return "Group DM"
        case .channel, .group:
            return "#\(item.channel.name)" + (item.threadTs != nil || item.replies > 0 ? " · thread" : "")
        }
    }

    /// A message's time: "09:12" today, "Yesterday 09:12", else "Oct 30 09:12".
    nonisolated static func time(_ ts: String, now: Date, calendar: Calendar = .current) -> String {
        InboxChat.time(SlackTs.date(ts), now: now, calendar: calendar)
    }

    /// A message as shown: the machine's formatting when it gave one, else its plain text.
    nonisolated static func attributed(_ m: SlackMessage) -> AttributedString {
        m.formatted ?? AttributedString(m.text)
    }

    /// The pane's messages: the thread as read, or while it can't be read,
    /// what the inbox holds of it (the context, then the latest ask).
    nonisolated static func messages(_ item: SlackItem, read: [SlackMessage]?) -> [SlackMessage] {
        if let read, !read.isEmpty { return read }
        return item.context + [SlackMessage(ts: item.ts, author: item.author, text: item.text)]
    }

    // MARK: - The reply box

    /// Nudge's words, sent after the author's mention.
    nonisolated static let nudgeText = "gentle nudge on this one: any news?"

    /// "Reply in the thread as you…", "Reply in the DM as you…".
    nonisolated static func placeholder(_ item: SlackItem) -> String {
        item.channel.isDirect && item.threadTs == nil ? "Reply in the DM as you…" : "Reply in the thread as you…"
    }

    /// The machine's draft, when it wrote one: shown in the box as a suggestion you can clear.
    nonisolated static func suggestion(_ item: SlackItem) -> String? { InboxChat.suggestion(item.triage) }

    /// Nudge is offered while the thread waits on others.
    nonisolated static func offersNudge(_ item: SlackItem, now: Date) -> Bool {
        off(item, .nudge) == nil && SlackItems.split(item) == .waitingOnOthers
    }

    /// The primary's label: "Reply", or "Send nudge" once Nudge is picked.
    nonisolated static func sendLabel(nudging: Bool, again: Bool = false) -> String { again ? "Send again" : nudging ? "Send nudge" : "Reply" }

    /// What is said of a reply that may have been sent, and what the thread says since.
    nonisolated static func unsettledLine(_ u: UnsettledReply) -> String {
        let why = "It may have been sent: " + u.why + (u.why.hasSuffix(".") ? "" : ".")
        if !u.checked { return why + " Check the thread: it is read again before anything else can be sent." }
        return why + (u.isThere ? " It looks like it is in the thread: Done if it is. Send again posts it again."
                                : " It isn't in the thread as just read. Send again posts it again.")
    }

    /// The line beside it: "Sends only when you press Reply".
    nonisolated static func sendLine(nudging: Bool, author: String, again: Bool = false) -> String {
        if again { return "Posts another one, only when you press Send again" }
        return nudging ? "Sends only when you press Send nudge, mentioning @\(author)" : "Sends only when you press Reply"
    }

    /// Why Reply is off, or nil: no machine, or nothing written.
    nonisolated static func replyBlocker(setUp: Bool, text: String, sending: Bool, off: String? = nil, unsettled: UnsettledReply? = nil) -> String? {
        if !setUp { return "The Harness isn't connected: Settings → Integrations → Harness" }
        if let off { return "Off: \(off)" }
        if let unsettled, !unsettled.checked { return "Off: the thread is read first" }
        if sending { return "Sending…" }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Write a reply first" }
        return nil
    }

    // MARK: - The foot

    /// Make a ticket, or the ticket it made while that is still on the board.
    typealias Ticket = InboxChat.Ticket

    /// What the foot offers for an item: Make a ticket (in the machine's backlog),
    /// or the ticket it made while that is still on the board (`ref`).
    nonisolated static func ticket(_ item: SlackItem, board: Board) -> Ticket {
        InboxChat.openTicket(item.linkedTicket, ref: ref(item.id), board: board) ?? .make(line: "→ the Harness's backlog, the thread linked")
    }

    /// What a Slack ticket stands for outside the board: "slack:<item>".
    nonisolated static func ref(_ itemId: String) -> String { "slack:\(itemId)" }

    /// What the thread pane re-reads on: the item, its latest message and its
    /// replies. A read that brings a new message changes it; nothing else does.
    nonisolated static func threadKey(_ item: SlackItem?) -> String? {
        item.map { "\($0.id)|\($0.ts)|\($0.replies)|\($0.count)" }
    }

    /// Snooze's four, as the engine times them, with when each ends.
    typealias SnoozeRow = InboxChat.SnoozeRow

    nonisolated static func snoozeRows(now: Date, calendar: Calendar = .current) -> [SnoozeRow] {
        InboxChat.snoozeRows(now: now, calendar: calendar)
    }

    /// The Undo toast's line: "Done: Mika Kato in #incidents".
    nonisolated static func doneLine(_ item: SlackItem) -> String {
        "Done: \(item.author.name) in \(SlackWords.place(item.channel))"
    }

    // MARK: - The machine's

    /// "Globex can't be read: ratelimited. Read 12 m ago."
    nonisolated static func failingLine(_ w: MachineSlackWorkspace, now: Date) -> String {
        let name = w.name ?? "A workspace"
        let age = w.polledAt.map { " Read \(ChatWords.span(now.timeIntervalSince($0))) ago." } ?? " Never read."
        return "\(name) can't be read: \(w.error ?? "")\((w.error ?? "").hasSuffix(".") ? "" : ".")" + age
    }

    /// What a thread is said to be about: the candidate's title, "Something new", "Nothing here".
    nonisolated static func relationLabel(_ m: SlackMachineFacts) -> String {
        guard let r = m.relation else { return "About" }
        switch r.type {
        case .inProgress, .backlog: return "About " + (m.candidates.first { $0.id == r.target }?.title ?? "a ticket")
        case .newCandidate: return "Something new"
        case .none: return "About nothing here"
        case .ask, .unknown: return "About what?"
        }
    }

    nonisolated static func relationRows(_ m: SlackMachineFacts) -> [PopoverListRow] {
        // A closed ticket is no target the machine takes.
        m.candidates.filter { $0.kind == .open || $0.kind == .backlog }.map {
            PopoverListRow(id: "c:" + $0.id, title: $0.title ?? $0.id, detail: $0.kind == .backlog ? "in the backlog" : "a ticket")
        } + [PopoverListRow(id: "new", title: "Something new"), PopoverListRow(id: "none", title: "Nothing here")]
    }

    nonisolated static func relation(_ row: String, _ m: SlackMachineFacts) -> (MachineSlackItem.Relation.Kind, String?)? {
        switch row {
        case "new": return (.newCandidate, nil)
        case "none": return (.none, nil)
        default:
            guard let c = m.candidates.first(where: { "c:" + $0.id == row }) else { return nil }
            return (c.kind == .backlog ? .backlog : .inProgress, c.id)
        }
    }

    // MARK: - Not set up, failed

    /// What the tab shows above (or in place of) the list.
    enum Notice: Equatable, Sendable {
        /// No machine: the one "Connect a Harness" state.
        case connect
        /// Slack can't be read: the machine's words.
        case failed(String)
        case reading
        case empty
    }

    nonisolated static func notice(state: SlackInbox.State, sections: SlackItems.Sections, reading: Bool) -> Notice? {
        if state == .notSetUp { return .connect }
        if case .failed(let why) = state { return .failed(why) }
        let shown = sections.open + sections.settled.count
        if shown == 0 { return reading || state == .checking ? .reading : .empty }
        return nil
    }

    /// "Slack refused the token (invalid_auth)." The card's line.
    nonisolated static func failedLine(_ why: String, readAgo: String?) -> String { InboxChat.failedLine(why, readAgo: readAgo) }

    /// "12 m ago", for the card.
    nonisolated static func ago(_ at: Date?, now: Date) -> String? { InboxChat.ago(at, now: now) }

    // MARK: - The sidebar's foot

    typealias Foot = InboxChat.Foot

    /// "Slack live · acme.slack.com" (green) while the machine's socket runs; amber
    /// while it reconnects or Slack can't be read; grey with live updates off. None with no machine.
    nonisolated static func foot(setUp: Bool, state: SlackInbox.State, socket: SlackSocketState, account: SlackAccount?,
                                 readEveryMinutes: Int) -> Foot? {
        guard setUp else { return nil }
        let host = account.map(\.host).flatMap { $0.isEmpty ? nil : $0 }
        func line(_ head: String) -> String { head + (host.map { " · \($0)" } ?? "") }
        if case .failed = state {
            return Foot(text: line("Slack can't be read"), tone: .down, help: "Open the Inbox's Slack tab: it says why")
        }
        switch socket {
        case .connected:
            return Foot(text: line("Slack live"), tone: .live, help: "Live updates are on: a new message is read within seconds")
        case .disconnected:
            return Foot(text: line("Slack reconnecting"), tone: .down,
                        help: "Live updates are reconnecting; the Harness still reads Slack every \(ChatWords.minutes(readEveryMinutes))")
        case .off:
            return Foot(text: line("Slack"), tone: .off,
                        help: "The Harness reads Slack every \(ChatWords.minutes(readEveryMinutes)). Live updates are off there.")
        }
    }
}

// MARK: - The pane's state

/// The Slack tab's state, in memory only: the picked row, what you wrote
/// in each reply box, the thread shown (read when picked, never kept), the
/// sheet and the Undo. Every action is asked of the machine through
/// `SlackInbox` (`reply`, `done`, `undoDone`, `snooze`, `openInSlack`), each
/// from your click or key.
///
/// Nothing outlives its use: the thread goes when another row is picked or
/// the tab is left (`left`); a draft goes when its item is done, when the
/// machine goes (the engine's set-up state, watched), and when the window
/// closes (`windowClosed`).
@MainActor
@Observable
final class InboxSlackPane {
    static let shared = InboxSlackPane()

    struct ShownThread: Equatable {
        let id: String
        let messages: [SlackMessage]
    }

    var slack: SlackInbox
    var selected: String?
    /// What you wrote, by item: never on disk.
    var drafts: [String: String] = [:]
    /// The items whose box holds the model's draft as it came.
    private(set) var suggested: Set<String> = []
    /// The items whose suggestion was offered once (cleared stays cleared).
    @ObservationIgnored private var offered: Set<String> = []
    /// Nudge picked: the send mentions the author.
    private(set) var nudging: Set<String> = []
    private(set) var thread: ShownThread?
    private(set) var threadProblem: String?
    private(set) var sending: String?
    private(set) var sendProblem: String?
    /// The item Done just took, for Undo; and when.
    private(set) var lastDone: (id: String, line: String)?
    private(set) var doneCount = 0
    /// Bumped by R: the view focuses the box.
    private(set) var replyFocusAsks = 0
    var snoozing = false
    /// The machine's folded groups that are open, its ticket's sheet (an item's id) and its watches' sheet.
    var openGroups: Set<String> = []
    var ticketing: String?
    var watching = false
    /// The pickers of a thread's kind and of what it is about.
    var pickingKind = false
    var relating = false
    /// The rows as last shown, to land on the next one when one leaves.
    @ObservationIgnored private var lastIds: [String] = []

    @ObservationIgnored private var watchingSetUp = false

    init(slack: SlackInbox = .shared) {
        self.slack = slack
        watchSetUp()
    }

    /// The machine goes: every draft and the thread go.
    private func watchSetUp() {
        guard !watchingSetUp else { return }
        watchingSetUp = true
        withObservationTracking { _ = slack.isSetUp } onChange: { [weak self] in
            // Heard as it changes: read the new value a turn later, then watch again.
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.watchingSetUp = false
                if !self.slack.isSetUp { self.forgetAll() }
                self.watchSetUp()
            }
        }
    }

    /// The tab is left: the thread shown goes (it's read again when shown).
    func left() {
        thread = nil
        threadProblem = nil
        snoozing = false
        pickingKind = false
        relating = false
    }

    /// The window closed, or the machine went: nothing typed or read is kept.
    func forgetAll() {
        left()
        drafts = [:]
        suggested = []
        offered = []
        nudging = []
        sendProblem = nil
        ticketing = nil
        watching = false
        openGroups = []
        lastDone = nil
    }

    func windowClosed() { forgetAll() }

    private func forgetDraft(_ id: String) {
        drafts[id] = nil
        suggested.remove(id)
        nudging.remove(id)
    }

    var item: SlackItem? { selected.flatMap { slack.item($0) } }

    /// The rows shown changed: the selection stays, or lands on the row that took its place.
    func follow(_ ids: [String]) {
        let next = InboxSlack.next(after: selected, in: lastIds, now: ids)
        lastIds = ids
        // A draft whose item is gone or done (here, or in Slack itself) goes with it; a snoozed one's stays.
        for id in drafts.keys where slack.item(id).map({ $0.doneAt != nil }) ?? true { forgetDraft(id) }
        if next != selected { pick(next) }
    }

    func pick(_ id: String?) {
        guard selected != id else { return }
        selected = id
        snoozing = false
        pickingKind = false
        relating = false
        sendProblem = nil
        // The thread shown is the picked row's only: another's is read when it shows.
        if thread?.id != id { thread = nil; threadProblem = nil }
        guard let id, let item = slack.item(id), !offered.contains(id) else { return }
        offered.insert(id)
        if let s = InboxSlack.suggestion(item), (drafts[id] ?? "").isEmpty {
            drafts[id] = s
            suggested.insert(id)
        }
    }

    func step(down: Bool) {
        pick(InboxKeys.step(lastIds, from: selected, down: down))
    }

    func draft(_ id: String) -> String { drafts[id] ?? "" }

    func setDraft(_ id: String, _ text: String) {
        guard drafts[id] != text else { return }
        drafts[id] = text
        suggested.remove(id)
    }

    /// Clear: the suggestion goes, the box is yours.
    func clearSuggestion(_ id: String) {
        drafts[id] = ""
        suggested.remove(id)
    }

    /// Nudge: the box holds the nudge's words (yours if you wrote some), and the send mentions the author.
    func nudge(_ id: String) {
        if draft(id).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || suggested.contains(id) {
            drafts[id] = InboxSlack.nudgeText
            suggested.remove(id)
        }
        nudging.insert(id)
        replyFocusAsks += 1
    }

    func cancelNudge(_ id: String) { nudging.remove(id) }

    func askReplyFocus() { replyFocusAsks += 1 }

    /// To a group's first row, unfolding it.
    func go(to group: InboxSlack.Group?) {
        guard let group, let first = group.items.first else { return }
        if group.folds { openGroups.insert(group.id) }
        pick(first.id)
    }

    /// One step up or down, from what is shown; unsorted steps from P2.
    func stepPriority(_ id: String, up: Bool) {
        guard let item = slack.item(id) else { return }
        let all = ChatPriority.allCases, at = all.firstIndex(of: item.priority ?? .p2) ?? 2
        let next = at + (up ? -1 : 1)
        if all.indices.contains(next) { slack.setPriority(id, all[next]) }
    }

    /// A key of the machine's Slack tab; what asks or opens is its surface's.
    func perform(_ action: SlackKeys.Action, stroke: KeyStroke, groups: [InboxSlack.Group], store: BoardStore, onOpen: (UUID) -> Void) {
        switch action {
        case .up: step(down: false)
        case .down: step(down: true)
        case .first: if let id = InboxSlack.ids(groups).first { pick(id) }
        case .last: if let id = InboxSlack.ids(groups).last { pick(id) }
        case .previousSplit: go(to: InboxSlack.step(from: selected, by: -1, in: groups))
        case .nextSplit: go(to: InboxSlack.step(from: selected, by: 1, in: groups))
        case .split:
            guard let n = Int(stroke.keycap), InboxSlack.splits.indices.contains(n - 1) else { return }
            go(to: groups.first { $0.id == InboxSlack.splits[n - 1].rawValue })
        case .watches: watching = true
        case .refresh: Task { await slack.refresh() }
        case .reply, .ticket, .done, .snooze, .open, .nudge, .raise, .lower, .kind, .relation, .openTicket:
            guard let id = selected, let item = slack.item(id) else { return }
            switch action {
            case .reply: askReplyFocus()
            case .ticket: makeTicket(id)
            case .done: Task { await done(id) }
            case .snooze: snoozing = true
            case .open: openInSlack(id)
            case .nudge: nudge(id)
            case .raise: stepPriority(id, up: true)
            case .lower: stepPriority(id, up: false)
            case .kind: pickingKind = true
            case .relation: relating = true
            case .openTicket:
                if case .open(let ticket, _) = InboxSlack.ticket(item, board: store.board) { onOpen(ticket) } else { openInSlack(id) }
            default: break
            }
        }
    }

    /// The thread, read when the row is picked; kept only while it shows.
    func loadThread(_ id: String) async {
        if thread?.id != id { thread = nil }
        threadProblem = nil
        do {
            let read = try await slack.readThread(id)
            guard selected == id else { return }
            thread = ShownThread(id: id, messages: read.messages)
            threadProblem = read.note
        } catch is CancellationError {
        } catch {
            guard selected == id else { return }
            threadProblem = "The thread couldn't be read: \(error.localizedDescription)"
        }
    }

    /// Reply (or Send nudge): your words, as you, in the thread; then the
    /// item is done, answered. Only from your click or ⌘↩.
    func send(_ id: String) async {
        let text = draft(id)
        guard sending == nil, InboxSlack.replyBlocker(setUp: slack.isSetUp, text: text, sending: false, off: InboxSlack.off(slack.item(id), .reply),
                                                                    unsettled: slack.unsettled[id]) == nil else { return }
        sending = id
        sendProblem = nil
        defer { sending = nil }
        do {
            try await slack.reply(id, text: text, nudge: nudging.contains(id))
            drafts[id] = nil
            suggested.remove(id)
            nudging.remove(id)
        } catch {
            guard slack.unsettled[id] != nil else {
                sendProblem = "Not sent: \(error.localizedDescription)"
                return
            }
            // It may be there: the thread is read from Slack now. Nothing is sent again by itself.
            sendProblem = nil
            await loadThread(id)
        }
    }

    /// Done, with Undo for a moment.
    func done(_ id: String) async {
        guard let item = slack.item(id), item.doneAt == nil else { return }
        lastDone = (id, InboxSlack.doneLine(item))
        doneCount += 1
        forgetDraft(id)
        if thread?.id == id { thread = nil }
        await slack.done(id)
        // The machine refused it: there is nothing to undo.
        if let item = slack.item(id), item.doneAt == nil, lastDone?.id == id { lastDone = nil }
    }

    func undo() {
        guard let d = lastDone else { return }
        slack.undoDone(d.id)
        lastDone = nil
        pick(d.id)
    }

    /// The toast's time is up.
    func forgetUndo(_ count: Int) { if count == doneCount { lastDone = nil } }

    func snooze(_ id: String, until: Date) {
        snoozing = false
        slack.snooze(id, until: until)
    }

    func openInSlack(_ id: String) { slack.openInSlack(id) }

    /// Make a ticket: the machine's sheet, once its backlog takes one from this thread.
    @discardableResult
    func makeTicket(_ id: String) -> Bool {
        guard let item = slack.item(id), InboxSlack.off(item, .task) == nil else { return false }
        ticketing = id
        return true
    }
}
