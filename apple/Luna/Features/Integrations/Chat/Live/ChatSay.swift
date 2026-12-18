import Foundation

/// When a buddy line of the Inbox may be said, and how several become one.
enum ChatSay {
    /// A line waits for a focus, an approval, a question, a pinned island or a busy island.
    @MainActor
    static func canInterrupt(state: IslandState = .shared, pomodoro: PomodoroEngine = .shared) -> Bool {
        let focusing = pomodoro.isRunning && pomodoro.phase.isFocus
        let busyElsewhere = state.mode == .expanded && state.view != .overview && state.view != .empty
        return !focusing && !state.isPinned && state.pendingApproval == nil && state.pendingQuestion == nil && !busyElsewhere
    }

    /// The one guard against saying a thing twice: once the machine works out the inbox, what it reads is
    /// said from its notices (`/notices`, `InboxSay`) alone, unless it said it makes none. What Luna reads
    /// itself it always says itself.
    @MainActor
    static func saysOwn(byMachine: Bool, noNotices: Bool? = nil, machine: InboxMachine = .shared) -> Bool {
        !byMachine || (noNotices ?? machine.makesNoNotices)
    }

    /// One line for what changed: the most pressing, "— and 2 more".
    static func line(_ notices: [ChatNotice]) -> String? {
        guard let first = notices.first else { return nil }
        return notices.count == 1 ? first.text : first.text + " — and \(notices.count - 1) more"
    }
}
