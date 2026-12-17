import Foundation
import LunaMachine
import Observation
import AppKit
import BuddyEngine

/// Slack for the rest of Luna: what the Luna machine says of it, kept for the
/// Inbox's Slack tab, the buddy's lines, mentions and the session tools, and
/// what you do to it (each only from your click, asked of the machine).
///
/// The machine holds Slack: it reads, sorts, answers and owns the rules.
/// Luna makes no Slack call. Its items, threads and drafts are in memory only,
/// never on this Mac's disk nor in Luna's log.
@MainActor
@Observable
final class SlackInbox {
    static let shared: SlackInbox = {
        let inbox = SlackInbox()
        inbox.onNotices = { SlackSay.shared.say($0) }
        return inbox
    }()

    /// What the connection strip says: `notSetUp` is no machine.
    enum State: Equatable, Sendable {
        case notSetUp
        case checking
        case connected
        case failed(String)
    }

    /// The machine's rules, as the rows read them.
    private(set) var settings = SlackMachine.settings(nil, nil)
    private(set) var state: State = .notSetUp
    private(set) var socket: SlackSocketState = .off
    /// A machine is set and serves Slack: what the tab, the badge and the sidebar read.
    private(set) var isSetUp = false
    /// The machine's workspaces and watches, as last said.
    private(set) var machineWorkspaces: [MachineSlackWorkspace] = []
    private(set) var machineWatches: [MachineSlackWatch] = []
    /// The machine can't be reached: what is shown is what it last said.
    private(set) var machineDown = false
    /// Replies that may have been sent, by item.
    private(set) var unsettled: [String: UnsettledReply] = [:]
    /// Why the last thing done to an item didn't go through, by item.
    private(set) var refusals: [String: String] = [:]
    /// Every item, by id. Text and words in memory only.
    private(set) var items: [String: SlackItem] = [:]
    /// The groups, as of the last read or minute (`now`).
    private(set) var sections = SlackItems.Sections()
    /// The clock `sections` was worked out at: what a view reads to redraw each minute.
    private(set) var now: Date
    private(set) var lastRead: Date?
    private(set) var reading = false
    /// The machine's words for the last read that failed; nil once one succeeds.
    private(set) var problem: String?

    /// What changed worth saying; the shared inbox hands it to `SlackSay`.
    @ObservationIgnored var onNotices: @MainActor ([SlackItems.Notice]) -> Void = { _ in }

    @ObservationIgnored private weak var machine: (any SlackMachineActions)?
    /// A reply's key until its answer is known: the same words again are the same reply.
    @ObservationIgnored private var replyKeys: [String: (words: String, key: String)] = [:]
    @ObservationIgnored private let clock: @MainActor () -> Date
    @ObservationIgnored private let calendar: Calendar
    /// What the last look saw, so the next one says only what changed.
    @ObservationIgnored private var seen: [String: SlackItems.Seen] = [:]
    /// A thread Teams' same-ask band linked to a ticket: in memory, over what the machine says of the thread.
    @ObservationIgnored private var linkedHere: [String: UUID] = [:]

    init(clock: @escaping @MainActor () -> Date = { Date() }, calendar: Calendar = .current) {
        self.clock = clock
        self.calendar = calendar
        now = clock()
    }

    // MARK: - From the machine

    #if !APPSTORE
    /// What the machine holds now; nil: no machine, or another one.
    func take(_ domain: MachineSlackDomain?) {
        machine = domain
        isSetUp = domain != nil
        guard let domain else {
            reset()
            return
        }
        let snapshot = domain.snapshot, values = domain.values
        let first = items.isEmpty
        let next = Dictionary((snapshot?.items ?? []).map { ($0.id, withLink(SlackMachine.item($0, vips: values?.vips ?? []))) }, uniquingKeysWith: { a, _ in a })
        let shown = SlackMachine.settings(values, snapshot)
        if settings != shown { settings = shown }
        let present = snapshot?.workspaces ?? []
        if machineWorkspaces != present { machineWorkspaces = present }
        let watching = snapshot?.watches ?? []
        if machineWatches != watching { machineWatches = watching }
        let stateNow = SlackMachine.state(snapshot, problem: domain.problem, on: domain.kept?.enabled)
        if state != stateNow { state = stateNow }
        let down = domain.problem != nil
        if machineDown != down { machineDown = down }
        let socketNow = SlackMachine.socket(snapshot)
        if socket != socketNow { socket = socketNow }
        lastRead = SlackMachine.lastRead(snapshot)
        guard items != next else { return }
        items = next
        // The first list is what was there already, nothing new to say.
        recompute(notify: !first)
    }
    #endif

    private func withLink(_ item: SlackItem) -> SlackItem {
        guard item.linkedTicket == nil, let ticket = linkedHere[item.id] else { return item }
        var linked = item
        linked.linkedTicket = ticket
        return linked
    }

    /// The thread now points at the ticket (nil: at the machine's own, or none): what the same-ask band shows of it.
    func linked(_ id: String, ticket: UUID?) {
        linkedHere[id] = ticket
        guard var item = items[id] else { return }
        item.linkedTicket = ticket ?? item.machine.task.flatMap(UUID.init(uuidString:))
        guard item != items[id] else { return }
        items[id] = item
        recompute(notify: false)
    }

    /// No machine: nothing is held.
    private func reset() {
        settings = SlackMachine.settings(nil, nil)
        state = .notSetUp
        socket = .off
        machineWorkspaces = []
        machineWatches = []
        machineDown = false
        refusals = [:]
        unsettled = [:]
        replyKeys = [:]
        linkedHere = [:]
        reading = false
        lastRead = nil
        problem = nil
        items = [:]
        seen = [:]
        recompute(notify: false)
    }

    /// The stream's ping stands for the minute: the clocks and the groups move on, with no timer.
    func tick() {
        guard isSetUp, !calendar.isDate(clock(), equalTo: now, toGranularity: .minute) else { return }
        recompute(notify: true)
    }

    /// Works the groups out again at the clock's time, and says what changed.
    private func recompute(notify: Bool) {
        let at = clock()
        now = at
        let shown = Array(items.values)
        let next = SlackItems.sections(shown, now: at)
        if next != sections { sections = next }
        if notify {
            let said = SlackItems.notices(before: seen, after: shown, now: at, settings: settings, calendar: calendar)
            if !said.isEmpty { onNotices(said) }
        }
        seen = SlackItems.seen(shown, now: at)
    }

    // MARK: - What you do (each only from your click, asked of the machine)

    /// Refresh: the machine reads now.
    func refresh() async {
        guard let machine, !reading else { return }
        reading = true
        do { try await machine.refresh(); problem = nil } catch { problem = Self.words(error) }
        reading = false
    }

    /// Posts your reply as you through the machine, in the item's thread (a DM's row in the DM itself);
    /// `nudge` first mentions its author. Then the item is done, answered by you.
    func reply(_ id: String, text: String, nudge: Bool = false) async throws {
        guard let item = items[id] else { return }
        guard let machine else { throw SlackError.failed(Self.unconnected) }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        let before = unsettled[item.id]
        if let before, !before.checked { throw SlackError.failed(InboxSlack.unsettledLine(before)) }
        // Only a draft sent exactly as it was shown is the draft's own.
        let draft = item.machine.draft.flatMap { $0.text == words ? (id: $0.id, hash: $0.hash) : nil }
        let said = (nudge ? "nudge:" : "") + words
        let kept = before?.isSpent == true ? nil : replyKeys[item.id].flatMap { $0.words == said ? $0.key : nil }
        let key = kept ?? UUID().uuidString
        replyKeys[item.id] = (said, key)
        let since = clock()
        func mayBeThere(_ why: String, spent: Bool) -> SlackError {
            if spent { replyKeys[item.id] = nil }
            let left = UnsettledReply(words: words, why: why, since: since, isSpent: spent)
            unsettled[item.id] = left
            return .failed(InboxSlack.unsettledLine(left))
        }
        do {
            try await machine.reply(item.id, text: words, nudge: nudge, draft: draft, key: key)
            replyKeys[item.id] = nil
            unsettled[item.id] = nil
        } catch let error as MachineError where error.isRefusal && error.refusal != .idempotencyPending {
            // It said nothing was sent. Where the key is free, the same one tries again.
            if !["slack_failed", "slack_rate_limited", "credential_changed"].contains(error.code ?? "") { replyKeys[item.id] = nil }
            throw SlackError.failed(error.message)
        } catch let error as MachineError {
            let answered = if case .api = error { true } else { false }
            throw mayBeThere(error.message, spent: answered)
        } catch {
            // The connection moved on while it was out.
            throw mayBeThere("Luna didn't hear whether it was sent.", spent: false)
        }
    }

    /// Done; the machine moves your read cursor in Slack when its Mark read is on. Undo doesn't move it back.
    func done(_ id: String) async {
        guard let item = items[id], item.doneAt == nil else { return }
        await askMachine(id) { try await $0.setDone(id, true) }
        if refusals[id] == nil { unsettled[id] = nil }
    }

    /// Undo Done: back where it was.
    func undoDone(_ id: String) {
        Task { await askMachine(id) { try await $0.undo(id) } }
    }

    /// Snoozed until then (`ChatItems.snoozeOptions`); nil wakes it.
    func snooze(_ id: String, until: Date?) {
        Task { await askMachine(id) { try await $0.snooze(id, until: until) } }
    }

    /// A priority by your hand: no rule or model moves it again.
    func setPriority(_ id: String, _ p: ChatPriority) {
        Task { await askMachine(id) { try await $0.setPriority(id, p.wire) } }
    }

    /// What a thread is, by your hand.
    func setKind(_ id: String, _ kind: String) async { await askMachine(id) { try await $0.setKind(id, kind) } }

    /// What a thread is about: one of the machine's candidates, a new one, or nothing.
    func relate(_ id: String, _ relation: MachineSlackItem.Relation.Kind, target: String? = nil) async {
        await askMachine(id) { try await $0.relate(id, relation, target: target) }
    }

    /// A ticket in the machine's backlog from your title; the board's id of it. The same title pressed
    /// again after no answer is the same ticket.
    func makeMachineTicket(_ id: String, title: String) async throws -> UUID? {
        guard let machine else { throw SlackError.failed(Self.unconnected) }
        let said = "ticket:" + title
        let key = replyKeys[said + id].flatMap { $0.words == said ? $0.key : nil } ?? UUID().uuidString
        replyKeys[said + id] = (said, key)
        do {
            let made = try await machine.makeTicket(id, title: title, key: key)
            replyKeys[said + id] = nil
            return UUID(uuidString: made)
        } catch let error as MachineError {
            if error.isRefusal { replyKeys[said + id] = nil }
            throw SlackError.failed(error.message)
        }
    }

    /// One thing done to the watches; why not, when the machine refused it.
    func watches(_ act: (any SlackMachineActions) async throws -> Void) async -> String? {
        guard let machine else { return Self.unconnected }
        do { try await act(machine); return nil } catch is CancellationError { return nil } catch { return Self.words(error) }
    }

    /// One thing done to an item: what the machine refused is said beside it, and nothing here changes.
    private func askMachine(_ id: String, _ act: (any SlackMachineActions) async throws -> Void) async {
        guard let machine else { refusals[id] = Self.unconnected; return }
        refusals[id] = nil
        do { try await act(machine) } catch is CancellationError {} catch { refusals[id] = Self.words(error) }
    }

    /// The thread's link in Slack.
    func permalink(_ id: String) -> URL? {
        items[id].flatMap { URL(string: $0.permalink) }
    }

    /// Open in Slack ↗: the permalink, in Slack or the browser.
    func openInSlack(_ id: String) {
        guard !HookServer.isTestHost, let url = permalink(id) else { return }
        NSWorkspace.shared.open(url)
    }

    /// The thread, for the pane, and what stopped it being read whole: the machine then gives what it last stored.
    /// Read when shown, never kept.
    func readThread(_ id: String) async throws -> (messages: [SlackMessage], note: String?) {
        #if DEBUG
        if let shown = previewThreads[id] { return (shown, nil) }
        #endif
        guard let machine else { throw SlackError.failed(Self.unconnected) }
        let waiting = unsettled[id]?.id
        do {
            let t = try await machine.thread(id)
            // Slack's own word, asked since: the machine's stored copy says nothing of it.
            if t.error == nil, let waiting, var left = unsettled[id], left.id == waiting {
                left.checked = true
                left.isThere = t.messages.contains { $0.mine && $0.text.hasSuffix(left.words) && SlackTs.date($0.ts) > left.since.addingTimeInterval(-120) }
                unsettled[id] = left
            }
            let messages = t.messages.map { SlackMessage(ts: $0.ts, author: SlackAuthor($0.author), text: $0.text, files: $0.files, mine: $0.mine,
                                                         formatted: SlackMachine.attributed($0.runs)) }
            let note = t.error.map { "Slack didn't answer (\($0)): this is what the Harness last stored." }
                ?? (t.truncated ? "A long thread: its first message and the latest ones." : nil)
            return (messages, note)
        } catch let error as MachineError {
            throw SlackError.failed(error.message)
        }
    }

    func item(_ id: String) -> SlackItem? { items[id] }

    /// Several workspaces: what is shown of one says which. Nil where they don't mix.
    func workspaceTag(_ item: SlackItem) -> String? {
        let named = machineWorkspaces.filter { $0.team != nil }
        guard named.count > 1, let team = item.machine.workspace else { return nil }
        return named.first { $0.team == team }?.name ?? team
    }

    /// The workspaces whose last read failed while others' didn't: each says so beside the list.
    var failingWorkspaces: [MachineSlackWorkspace] {
        let failing = machineWorkspaces.filter { $0.error != nil }
        return failing.count == machineWorkspaces.count ? [] : failing
    }

    nonisolated private static let unconnected = "The Harness isn't connected, so nothing was sent."
    nonisolated private static func words(_ error: any Error) -> String { (error as? MachineError)?.message ?? error.localizedDescription }

    // MARK: - Words

    /// "Inbox · Slack"'s line: "4 open · 2 past their reply time · quiet hours from 20:00".
    var headline: String { SlackWords.headline(sections, settings: settings, now: now, calendar: calendar) }

    #if DEBUG
    /// Snapshots: the thread pane's messages, as a read would have brought them.
    @ObservationIgnored var previewThreads: [String: [SlackMessage]] = [:]

    /// Tests and snapshots: what a read would have left.
    func preview(state: State, socket: SlackSocketState = .off, items: [SlackItem] = [], lastRead: Date? = nil, account: SlackAccount? = nil) {
        if let account { settings.account = account }
        isSetUp = state != .notSetUp
        self.state = state
        self.socket = socket
        self.items = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.lastRead = lastRead
        recompute(notify: false)
    }
    #endif
}

/// The buddy's lines about Slack, held like GitHub's (`GitHubActivity.say`)
/// and the plan's (`PlanSay`): never during focus, over an approval or a
/// question, or while the island shows something else; held and said when
/// that ends, if the item is still open. One line is held: the most pressing.
@MainActor
@Observable
final class SlackSay {
    static let shared = SlackSay()

    @ObservationIgnored private let island: IslandState
    @ObservationIgnored private let pomodoro: PomodoroEngine
    @ObservationIgnored private let focus: FocusSession
    @ObservationIgnored private let sounds: SoundEngine
    @ObservationIgnored private let inbox: SlackInbox

    init(island: IslandState = .shared, pomodoro: PomodoroEngine = .shared, focus: FocusSession = .shared,
         sounds: SoundEngine = .shared, inbox: SlackInbox = .shared) {
        self.island = island
        self.pomodoro = pomodoro
        self.focus = focus
        self.sounds = sounds
        self.inbox = inbox
    }

    /// The last line said: what the Inbox and Home's Up next can show.
    private(set) var said: SlackItems.Notice?
    /// The focus `said` came through (`PomodoroEngine.focusID`), let through
    /// it by Settings → Focus; nil when said outside a focus. The closed
    /// rung lights for it while that focus lasts (`CompactRung.Inputs.letThrough`).
    private(set) var saidInFocus: Int?
    @ObservationIgnored private var held: SlackItems.Notice?
    @ObservationIgnored private var watching = false

    /// What the log says of a line: its item's id, kind and priority, never
    /// its words (the log is a file on disk).
    nonisolated static func logLine(_ n: SlackItems.Notice, held: Bool) -> String {
        "Slack: buddy \(held ? "holds" : "says") \(n.kind) \(n.priority?.label ?? "unsorted") for \(n.itemId)"
    }

    func say(_ notices: [SlackItems.Notice]) {
        guard ChatSay.saysOwn(byMachine: true) else { return }
        guard var first = notices.first else { return }
        first.text = ChatSay.line(notices) ?? first.text
        guard ChatSay.canInterrupt(letThrough: ChatSay.getsThrough(first, state: island), state: island, pomodoro: pomodoro) else {
            // A focus counts what it holds, by item and priority (`FocusSession`), never the words.
            for n in notices { focus.heldMessage(id: "slack:\(n.itemId)", source: "Slack", priority: n.priority?.label) }
            if let h = held, (h.priority?.rank ?? 9) < (first.priority?.rank ?? 9), inbox.item(h.itemId)?.doneAt == nil { return watch() }
            held = first
            HookServer.writeLog(Self.logLine(first, held: true))
            return watch()
        }
        said = first
        saidInFocus = CompactRung.focusSaidIn(running: pomodoro.isRunning,
                                              isFocus: pomodoro.phase.isFocus,
                                              focusID: pomodoro.focusID)
        HookServer.writeLog(Self.logLine(first, held: false))
        sounds.play(first.priority == .p0 ? "question" : "blip")
        island.buddy.emote(.wink, silent: true)
    }

    private func watch() {
        guard !watching else { return }
        watching = true
        withObservationTracking {
            let s = island
            _ = s.pendingApproval; _ = s.pendingQuestion; _ = s.mode; _ = s.view; _ = s.isPinned
            _ = pomodoro.isRunning
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let me = self else { return }
                me.watching = false
                guard let held = me.held else { return }
                // The same let-through as when it came: a P0 held behind an approval goes once that is answered, not at the break.
                guard ChatSay.canInterrupt(letThrough: ChatSay.getsThrough(held, state: me.island), state: me.island, pomodoro: me.pomodoro) else { me.watch(); return }
                me.held = nil
                // Still worth saying: the item is there and not done.
                guard let item = me.inbox.item(held.itemId), item.doneAt == nil else { return }
                me.say([held])
            }
        }
    }
}
