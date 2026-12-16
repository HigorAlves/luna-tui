import Foundation
import LunaCore
import Observation
import AppKit
import BuddyEngine

/// The buddy's lines about Teams, held like Slack's (`SlackSay`): never
/// during focus, over an approval or a question, or while the island shows
/// something else; held and said when that ends, if the item is still
/// open. Quiet hours and your Busy in Teams were applied before
/// (`TeamsItems.notices`). One line is held: the most pressing.
@MainActor
@Observable
final class TeamsSay {
    static let shared = TeamsSay()

    @ObservationIgnored private let island: IslandState
    @ObservationIgnored private let pomodoro: PomodoroEngine
    @ObservationIgnored private let focus: FocusSession
    @ObservationIgnored private let sounds: SoundEngine
    @ObservationIgnored private let inbox: TeamsInbox

    init(island: IslandState = .shared, pomodoro: PomodoroEngine = .shared, focus: FocusSession = .shared,
         sounds: SoundEngine = .shared, inbox: TeamsInbox = .shared) {
        self.island = island
        self.pomodoro = pomodoro
        self.focus = focus
        self.sounds = sounds
        self.inbox = inbox
    }

    private(set) var said: ChatNotice?
    /// The focus `said` came through (`PomodoroEngine.focusID`), let through
    /// it by Settings → Focus; nil when said outside a focus. The closed
    /// rung lights for it while that focus lasts (`CompactRung.Inputs.letThrough`).
    private(set) var saidInFocus: Int?
    @ObservationIgnored private var held: ChatNotice?
    @ObservationIgnored private var watching = false

    /// Luna's log; only `logLine`'s words go in.
    @ObservationIgnored var log: @MainActor (String) -> Void = { HookServer.writeLog($0) }

    var canInterrupt: Bool { ChatSay.canInterrupt }

    /// What the log says of a line: its item's id, its kind and priority,
    /// never its words (they quote the message and name the place and person).
    nonisolated static func logLine(_ n: ChatNotice, held: Bool) -> String {
        let kind = switch n.kind {
        case .reopened: "back from Done"
        case .overdue: "past its reply time"
        case .urgent: "needs you"
        }
        return "Teams: buddy \(held ? "holds" : "says") \(kind) (\(n.priority?.label ?? "unsorted")) for \(n.itemId)"
    }

    func say(_ notices: [ChatNotice]) {
        guard var first = notices.first else { return }
        first.text = ChatSay.line(notices) ?? first.text
        guard ChatSay.canInterrupt(letThrough: ChatSay.getsThrough(first, state: island), state: island, pomodoro: pomodoro) else {
            for n in notices { focus.heldMessage(id: "teams:\(n.itemId)", source: "Teams", priority: n.priority?.label) }
            if let h = held, (h.priority?.rank ?? 9) < (first.priority?.rank ?? 9), inbox.item(h.itemId)?.doneAt == nil { return watch() }
            held = first
            log(Self.logLine(first, held: true))
            return watch()
        }
        said = first
        saidInFocus = CompactRung.focusSaidIn(running: pomodoro.isRunning,
                                              isFocus: pomodoro.phase.isFocus,
                                              focusID: pomodoro.focusID)
        log(Self.logLine(first, held: false))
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
                guard let item = me.inbox.item(held.itemId), item.doneAt == nil else { return }
                me.say([held])
            }
        }
    }
}
