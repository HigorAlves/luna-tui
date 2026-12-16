import AppKit

/// Which of the Focus tab's three cards shows, pure
/// (docs/design/island/island-redesign.html, "Focus"): before, running, the end.
enum FocusScreen: Equatable, Sendable {
    /// What you focus on, who works beside you, the week.
    case before
    /// A focus running or paused: you, the agent beside you, what's held.
    case running
    /// A focus just ended: the recap, then the break or more.
    case recap
    /// The break running or paused.
    case onBreak

    nonisolated static func of(phase: PomodoroPhase, isRunning: Bool, focusInProgress: Bool,
                               breakWaits: Bool, hasRecap: Bool) -> FocusScreen {
        if phase.isFocus { return isRunning || focusInProgress ? .running : .before }
        if breakWaits { return hasRecap ? .recap : .before }
        return .onBreak
    }
}

/// The Focus tab's keys, a reducer: ↩ starts the focus (before) or the
/// break (the end), space pauses and resumes. Taken only through
/// `IslandWindowController.takeKeys`, while the tab shows and the island
/// already has the keyboard (a click in it): opening the tab never takes
/// the keyboard from the app in front.
enum FocusKeys {
    enum Action: Equatable, Sendable { case startFocus, startBreak, toggle }

    nonisolated static func action(code: UInt16, modifiers: NSEvent.ModifierFlags, screen: FocusScreen) -> Action? {
        let mods = modifiers.intersection([.command, .control, .option, .shift])
        guard mods.isEmpty else { return nil }
        switch (code, screen) {
        case (36, .before), (76, .before): return .startFocus
        case (36, .recap), (76, .recap): return .startBreak
        case (49, .running), (49, .onBreak): return .toggle
        default: return nil
        }
    }
}
