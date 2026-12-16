import Foundation

/// When a chat tool's buddy line may be said (`SlackSay`, `TeamsSay`), and how
/// several become one.
enum ChatSay {
    @MainActor
    static var canInterrupt: Bool { canInterrupt(letThrough: false) }

    /// `letThrough`: Settings → Focus lets this line through a focus (a P0, a
    /// VIP's): only the focus is set aside, never an approval, a question or the island busy.
    @MainActor
    static func canInterrupt(letThrough: Bool, state: IslandState = .shared, pomodoro: PomodoroEngine = .shared) -> Bool {
        let focusing = pomodoro.isRunning && pomodoro.phase.isFocus
        let busyElsewhere = state.mode == .expanded && state.view != .overview && state.view != .empty
        return (!focusing || letThrough) && !state.isPinned && state.pendingApproval == nil && state.pendingQuestion == nil && !busyElsewhere
    }

    /// The one guard against saying a thing twice: once the machine works out the inbox, what it reads is
    /// said from its notices (`/notices`, `InboxSay`) alone, unless it said it makes none. What Luna reads
    /// itself it always says itself.
    @MainActor
    static func saysOwn(byMachine: Bool, noNotices: Bool? = nil, machine: InboxMachine = .shared) -> Bool {
        !byMachine || (noNotices ?? machine.makesNoNotices)
    }

    /// Whether Settings → Focus lets this line through a focus.
    @MainActor
    static func getsThrough(_ n: ChatNotice, state: IslandState = .shared) -> Bool {
        FocusGate.messageGetsThrough(priority: n.priority, vip: n.vip, rules: state.focusRules)
    }

    /// One line for what changed: the most pressing, "— and 2 more".
    static func line(_ notices: [ChatNotice]) -> String? {
        guard let first = notices.first else { return nil }
        return notices.count == 1 ? first.text : first.text + " — and \(notices.count - 1) more"
    }
}
