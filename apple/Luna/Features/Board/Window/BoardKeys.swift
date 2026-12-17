import Foundation

/// The board's keyboard, as one table: what a key does with the focus on a card.
enum BoardKeys {
    enum Key: Equatable {
        case up, down, left, right, space, `return`, delete, escape
        case character(String)
    }

    enum Action: Equatable {
        case newTask, quickAdd, advance, openSession, openPullRequest
        case open, openSheet, close, delete
        case focusUp, focusDown, focusLeft, focusRight
        case toggleDone, moveToToday, todayMode
        /// I: the Inbox, or back to the board.
        case inboxMode
        /// The sidebar's search takes the cursor.
        case search
        /// 1 Urgent, 2 High, 3 Medium, 4 Low, 0 none: on the focused card or the selection.
        case priority(BoardPriority)
    }

    /// ⌃ and ⌥ combinations are never the board's: they are the system's and Luna's shortcuts.
    nonisolated static func action(for key: Key, command: Bool = false, shift: Bool = false,
                                   control: Bool = false, option: Bool = false) -> Action? {
        guard !control, !option else { return nil }
        switch key {
        case .up:    return .focusUp
        case .down:  return .focusDown
        case .left:  return command && shift ? nil : .focusLeft
        case .right: return command && shift ? nil : .focusRight
        case .space: return .open
        case .return: return command ? .openSheet : .open
        case .delete: return command || shift ? nil : .delete
        case .escape: return .close
        case .character(let c):
            guard !command else { return nil }
            switch c.lowercased() {
            case "c": return .newTask
            case "n": return .quickAdd
            case "a": return .advance
            case "o": return .openSession
            case "p": return .openPullRequest
            case "x": return .toggleDone
            case "t": return .moveToToday
            case "f": return .todayMode
            case "i": return .inboxMode
            case "/": return .search
            case "1": return .priority(.urgent)
            case "2": return .priority(.high)
            case "3": return .priority(.medium)
            case "4": return .priority(.low)
            case "0": return .priority(.none)
            default:  return nil
            }
        }
    }

    /// What still acts in Today, which hides the board's grid: the keys that
    /// need no focused card in it. Arrows, advance, done, delete and
    /// priority would act on cards you can't see.
    nonisolated static func worksInToday(_ action: Action) -> Bool {
        switch action {
        case .newTask, .todayMode, .inboxMode, .search, .close, .openSheet: true
        default: false
        }
    }

    /// What the board's keys still do in the Inbox, which takes its own
    /// (↑↓, A, ↩, esc: `InboxKeys`): the bands' keys and the search.
    nonisolated static func worksInInbox(_ action: Action) -> Bool {
        switch action {
        case .newTask, .todayMode, .inboxMode, .search: true
        default: false
        }
    }

    /// The shortcut table the footer and the docs show.
    static let legend: [(keys: String, does: String)] = [
        ("/", "find a task"), ("C", "new task"), ("1–4", "priority"), ("N", "quick add"), ("X", "done"), ("T", "to Today"), ("F", "Today mode"), ("I", "Inbox"), ("space", "open"), ("A", "advance"),
         ("O", "open session"), ("P", "open PR"), ("⌫", "delete"),
    ]
}

/// The Inbox's row walk, for the chat tabs: the item the arrows land on.
enum InboxKeys {
    /// The item the arrows land on: the next or previous shown, the first when none is.
    nonisolated static func step(_ ids: [String], from current: String?, down: Bool) -> String? {
        guard !ids.isEmpty else { return nil }
        guard let current, let i = ids.firstIndex(of: current) else { return down ? ids.first : ids.last }
        return ids[down ? min(ids.count - 1, i + 1) : max(0, i - 1)]
    }
}
