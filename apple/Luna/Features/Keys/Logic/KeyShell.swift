import Foundation

/// The keys that open the registry's own surfaces, under every surface: one
/// that binds x itself (ignore a draft) keeps it.
enum KeyShell: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable {
        case help, palette, menu
    }

    struct Facts: Hashable, Sendable {
        var hasPalette = true
        var hasMenu = true
    }

    static let scope = KeyScope.shell
    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.menu, "x", "actions", .app, weight: 70, word: "actions") { $0.hasMenu ? .on : .hidden },
        .init(.palette, ":", "command palette", .app, weight: 30, word: "command") { $0.hasPalette ? .on : .hidden },
        .init(.help, "?", "keys", .app, weight: 100, command: "help", word: "keys"),
    ]
}

/// Luna's window's modes, ⌘1–⌘6 in the switch's order (`AgentsView.Mode.ordered`): listed under every
/// surface of that window (its router switches modes), so the key help says them and a row runs them.
/// The press itself is the window's own shortcut, which comes before any surface.
enum WindowModeKeys: KeySurface {
    typealias Action = AgentsView.Mode
    struct Facts: Hashable, Sendable {}

    static let scope = KeyScope.window
    static let bindings: [KeyBinding<Action, Facts>] = AgentsView.Mode.ordered.map { mode in
        .init(mode, "cmd+\(mode.key)", "go to \(mode.name)", .app, word: mode.name)
    }
}
