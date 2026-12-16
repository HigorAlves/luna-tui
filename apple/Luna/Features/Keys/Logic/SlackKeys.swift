import Foundation
import LunaMachine

/// The Inbox's Slack tab while the Luna machine reads Slack: luna-tui's Slack
/// keys, as data. Off, the tab has `InboxChat.Key`, which Teams keeps. None
/// sends: r and N fill the box, whose own press sends.
enum SlackKeys: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable {
        case reply, ticket, done, snooze, open, nudge, raise, lower, kind, relation
        case up, down, first, last, previousSplit, nextSplit, split, openTicket
        case watches, refresh
    }

    struct Facts: Hashable, Sendable {
        /// Why each is off on the one picked, in the machine's words; nil when none is picked.
        var off: [MachineSlackAction.Name: String]? = [:]
        var priority: ChatPriority?
        var isDone = false
        var waitsOnOthers = false
        var hasLink = true
        var hasTicket = false
        var hasRows = true
        var reading = false
        /// The machine is out of reach: nothing can be sent or changed.
        var offline: String?
    }

    static let scope = KeyScope.slack
    static let none = "no message is picked"

    private static func act(_ action: MachineSlackAction.Name, _ more: @escaping @Sendable (Facts) -> String? = { _ in nil }) -> @Sendable (Facts) -> KeyAvailability {
        { f in
            guard let off = f.off else { return .off(none) }
            return (f.offline ?? off[action] ?? more(f)).map(KeyAvailability.off) ?? .on
        }
    }
    private static let moves: @Sendable (Facts) -> KeyAvailability = { $0.hasRows ? .on : .off("no message is shown") }

    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.reply, "r", "reply: the box, sent by its own press", .item, weight: 90, symbol: "arrowshape.turn.up.left", word: "reply", when: act(.reply)),
        .init(.ticket, "t", "ticket: in the Harness's backlog", .item, weight: 85, symbol: "tray.and.arrow.down", word: "ticket", when: act(.task)),
        .init(.done, "d", "done, with Undo", .item, weight: 80, symbol: "checkmark", word: "done", when: act(.done) { $0.isDone ? "already done" : nil }),
        .init(.snooze, "s", "snooze: 1 h, 3 h, tomorrow or Monday", .item, weight: 75, symbol: "moon.zzz", word: "snooze", when: act(.snooze)),
        .init(.open, "o", "open it in Slack", .item, weight: 60, symbol: "arrow.up.right", word: "open") { f in
            f.off == nil ? .off(none) : f.hasLink ? .on : .off("it has no link")
        },
        .init(.nudge, "N", "nudge: fills the box, mentions them", .item, weight: 70, symbol: "bell", word: "nudge",
              when: act(.nudge) { $0.waitsOnOthers ? nil : "only while waiting on them" }),
        .init(.raise, "!", "priority up one step", .item, weight: 40, symbol: "arrow.up", word: "up one",
              when: act(.priority) { $0.priority == .p0 ? "already P0" : nil }),
        .init(.lower, "-", "priority down one step", .item, weight: 39, symbol: "arrow.down", word: "down one",
              when: act(.priority) { $0.priority == .p3 ? "already P3" : nil }),
        .init(.kind, "c", "kind: what the thread is", .item, weight: 38, symbol: "tag", word: "kind", when: act(.kind)),
        .init(.relation, "L", "link: the work it is about", .item, weight: 37, symbol: "link", word: "link", when: act(.relation)),
        .init(.openTicket, "enter", "its ticket, else open it in Slack", .move, weight: 72, word: "follow") { f in
            f.off == nil ? .off(none) : f.hasTicket || f.hasLink ? .on : .off("it has neither")
        },
        .init(.up, "k / up", "previous message", .move, weight: 30, word: "up", when: moves),
        .init(.down, "j / down", "next message", .move, weight: 31, word: "down", when: moves),
        .init(.first, "gg", "first message", .move, weight: 8, word: "first", when: moves),
        .init(.last, "G", "last message", .move, weight: 8, word: "last", when: moves),
        .init(.previousSplit, "h / left", "previous group", .move, weight: 28, word: "previous"),
        .init(.nextSplit, "l / right", "next group", .move, weight: 29, word: "next"),
        .init(.split, "1-6", "that group, opened if it is folded", .move, weight: 10, word: "group"),
        .init(.watches, "W", "Watches: groups, words, channels", .app, weight: 55, word: "Watches"),
        .init(.refresh, "R", "read Slack now", .app, weight: 50, word: "read now") { f in
            f.offline.map(KeyAvailability.off) ?? (f.reading ? .off("Slack is being read") : .on)
        },
    ]
}

/// The watches' sheet.
enum WatchKeys: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable { case add, remove, toggle, floor, up, down }

    struct Facts: Hashable, Sendable {
        var picked = true
        var builtin = false
        var hasRows = true
        var hasWorkspace = true
    }

    static let scope = KeyScope.watches
    static let none = "no watch is picked"

    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.add, "n", "add a group, a word or a channel", .item, weight: 90, symbol: "plus", word: "add") { $0.hasWorkspace ? .on : .off("the Harness has no workspace") },
        .init(.remove, "d", "remove it", .item, weight: 80, risk: .destructive, symbol: "trash", word: "remove") { f in
            !f.picked ? .off(none) : f.builtin ? .off("a broadcast can only be switched off") : .on
        },
        .init(.toggle, "space", "on or off", .item, weight: 85, symbol: "power", word: "on or off") { $0.picked ? .on : .off(none) },
        .init(.floor, "e", "its floor, one step", .item, weight: 70, symbol: "arrow.up.to.line", word: "floor") { $0.picked ? .on : .off(none) },
        .init(.up, "k / up", "previous watch", .move, weight: 30, word: "up") { $0.hasRows ? .on : .off("there is no watch") },
        .init(.down, "j / down", "next watch", .move, weight: 31, word: "down") { $0.hasRows ? .on : .off("there is no watch") },
    ]

    /// None, then P3 up to P0, then none again.
    static func nextFloor(_ floor: MachineSlackPriority?) -> MachineSlackPriority? {
        switch floor {
        case nil, .unknown: .p3
        case .p3: .p2
        case .p2: .p1
        case .p1: .p0
        case .p0: nil
        }
    }
}

/// A watch as it was when its removal was asked about.
struct WatchTarget: KeyTarget {
    let id: String
    let name: String
    static let many = "watches"
}
