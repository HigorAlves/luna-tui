import Foundation
import LunaCore
import LunaMachine
import Observation
import BuddyEngine

/// The buddy's lines about what the Luna machine noticed (`/notices`), held
/// like Slack's (`SlackSay`) under the one set of rules (`ChatSay`): never
/// during focus, over an approval or a question, or while the island shows
/// something else. It says only what Luna would otherwise say itself of the
/// machine's (`ChatSay.saysOwn`), so nothing is said twice. Its log holds an
/// item's key and kind, never its words: Slack's are among them.
@MainActor
@Observable
final class InboxSay {
    static let shared = InboxSay()

    /// The last line said: over the notch's Inbox until it is left.
    private(set) var line: String?
    private(set) var said: ChatNotice?
    /// The focus it came through (`SlackSay.saidInFocus`).
    private(set) var saidInFocus: Int?
    @ObservationIgnored private var held: ChatNotice?
    @ObservationIgnored private var watching = false
    @ObservationIgnored private let inbox: InboxMachine
    /// A ticket's name by its id: "LUNA-14".
    @ObservationIgnored private let name: @MainActor (String) -> String?
    @ObservationIgnored private let canSay: @MainActor (ChatNotice) -> Bool
    @ObservationIgnored private let perform: @MainActor (ChatNotice) -> Void

    @ObservationIgnored private let focus: FocusSession
    @ObservationIgnored private let hooks: HookServer
    @ObservationIgnored private let pomodoro: PomodoroEngine
    @ObservationIgnored private let state: IslandState

    init(inbox: InboxMachine = .shared, store: BoardStore = .shared, sound: SoundEngine = .shared, state: IslandState = .shared,
         focus: FocusSession = .shared, hooks: HookServer = .shared, pomodoro: PomodoroEngine = .shared,
         name: (@MainActor (String) -> String?)? = nil,
         canSay: @escaping @MainActor (ChatNotice) -> Bool = { ChatSay.canInterrupt(letThrough: ChatSay.getsThrough($0)) },
         perform: (@MainActor (ChatNotice) -> Void)? = nil) {
        self.inbox = inbox
        self.name = name ?? { InboxSay.ticketName($0, in: store.board) }
        self.canSay = canSay
        self.perform = perform ?? { InboxSay.play($0, sound: sound, state: state) }
        self.focus = focus
        self.hooks = hooks
        self.pomodoro = pomodoro
        self.state = state
    }

    static func ticketName(_ id: String, in board: Board) -> String? {
        UUID(uuidString: id).flatMap { id in board.tasks.first { $0.id == id } }.map { board.displayId(of: $0) ?? "“\($0.title)”" }
    }

    static func play(_ notice: ChatNotice, sound: SoundEngine, state: IslandState) {
        sound.play(notice.priority == .p0 ? "question" : "blip")
        state.buddy.emote(.wink, silent: true)
    }

    /// The new notices: the ids of those said, or held to be said.
    func hear(_ notices: [MachineNotice]) -> [String] {
        let reads = inbox.reads
        let mine = notices.compactMap { notice -> (id: String, line: ChatNotice)? in
            guard reads.has(notice), !inbox.makesNoNotices else { return nil }
            return self.notice(notice).map { (notice.id, $0) }
        }
        say(mine.map(\.line))
        return mine.map(\.id)
    }

    /// Its words, from the item as it is now; nil once it needs nobody.
    func notice(_ notice: MachineNotice) -> ChatNotice? {
        let item = inbox.items?.first { $0.key == notice.itemKey }
        guard let text = Self.words(notice, item: item, name: name(notice.ref.id)) else { return nil }
        return ChatNotice(itemId: notice.itemKey, kind: notice.kind == .gateOverdue ? .overdue : .urgent, priority: item?.priority.flatMap(Self.priority), text: text)
    }

    nonisolated static func priority(_ p: MachineSlackPriority) -> ChatPriority? {
        switch p {
        case .p0: .p0
        case .p1: .p1
        case .p2: .p2
        case .p3: .p3
        case .unknown: nil
        }
    }

    nonisolated static func words(_ notice: MachineNotice, item: MachineInbox.Item?, name: String?) -> String? {
        let who = name ?? item?.title
        switch notice.kind {
        case .needsYou: return item.flatMap { i in who.map { "\($0) needs you: \(i.why)" } }
        case .escalated: return item.flatMap { i in who.map { "\($0) gave up: \(i.why)" } }
        case .paused: return item.flatMap { i in who.map { "\($0): \(i.why)" } }
        case .gateOverdue: return item.flatMap { i in who.map { "\($0) has waited past its time: \(i.why)" } }
        // The ticket itself needs nothing: no item, and its name alone says which.
        case .stageOverdue: return who.map { "\($0)'s stage is past its time" }
        case .jiraMoved: return who.map { "\($0)'s issue was moved in Jira" }
        case .pr: return item.map { "\($0.title): \($0.why)" }
        case .slack: return item.map { $0.why.isEmpty ? $0.title : "\($0.title): \($0.why)" }
        case .unknown: return nil
        }
    }

    nonisolated static func logLine(_ n: ChatNotice, held: Bool) -> String {
        // A Slack key names a channel and a time, never what was written there.
        "Inbox: buddy \(held ? "holds" : "says") \(n.kind) \(n.priority?.label ?? "no priority") for \(n.itemId)"
    }

    private func say(_ notices: [ChatNotice]) {
        // The most pressing leads; the rest are counted.
        let ordered = notices.enumerated().sorted { ($0.element.priority?.rank ?? 9, $0.offset) < ($1.element.priority?.rank ?? 9, $1.offset) }.map(\.element)
        guard var first = ordered.first else { return }
        first.text = ChatSay.line(ordered) ?? first.text
        guard canSay(first) else {
            for n in ordered { focus.heldMessage(id: "inbox:\(n.itemId)", source: "Inbox", priority: n.priority?.label) }
            if let h = held, (h.priority?.rank ?? 9) < (first.priority?.rank ?? 9), waits(h) { return watch() }
            held = first
            hooks.log(Self.logLine(first, held: true))
            return watch()
        }
        said = first
        line = first.text
        saidInFocus = CompactRung.focusSaidIn(running: pomodoro.isRunning, isFocus: pomodoro.phase.isFocus, focusID: pomodoro.focusID)
        hooks.log(Self.logLine(first, held: false))
        perform(first)
    }

    /// Its item still waits; one that never had an item was news, not a wait.
    private func waits(_ n: ChatNotice) -> Bool { inbox.items?.contains { $0.key == n.itemId } == true }

    /// The line let through this focus, still waiting.
    func letThrough(focusID: Int?) -> Bool {
        said.map { CompactRung.stillLetThrough(saidInFocus: saidInFocus, focusID: focusID, open: waits($0)) } ?? false
    }

    /// The notch's Inbox was left: its line was read.
    func left() { if line != nil { line = nil } }

    private func watch() {
        guard !watching else { return }
        watching = true
        withObservationTracking {
            let s = state
            _ = s.pendingApproval; _ = s.pendingQuestion; _ = s.mode; _ = s.view; _ = s.isPinned
            _ = pomodoro.isRunning
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.watching = false
                self.sayHeld()
            }
        }
    }

    /// What was held, once nothing holds it and while it still matters.
    func sayHeld() {
        guard let h = held else { return }
        guard canSay(h) else { return watch() }
        held = nil
        if waits(h) { say([h]) }
    }
}
