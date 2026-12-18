@testable import Luna
import LunaCore
import LunaDesign

/// A tiny surface with one of each: a gate key with a meaning per state, a
/// destructive key, a range, chords, a menu-only key, a key that is off with
/// why, one that moves.
enum DemoKeys: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable {
        case start, approve, delete, abort, jump, up, down, first, last, byStage, byRepo, fold, filter, post, resumeAll, needsYou
    }

    struct Facts: Hashable, Sendable {
        var state: State? = .draft
        var running = false
        enum State: CaseIterable, Hashable, Sendable { case draft, gate, done }

        static let fixtures: [Facts] = [nil, .draft, .gate, .done].flatMap { s in
            [false, true].map { Facts(state: s, running: $0) }
        }
    }

    static let scope = KeyScope.board
    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.start, "a", "start", .gate, weight: 90, command: "start", symbol: "play") { f in
            switch f.state { case nil: .off("no ticket selected"); case .draft: .on; default: .hidden }
        },
        .init(.approve, "a", "approve the plan", .gate, weight: 90, risk: .confirm, symbol: "checkmark") { $0.state == .gate ? .on : .hidden },
        .init(.delete, "d", "delete", .item, weight: 42, risk: .destructive, symbol: "trash") { $0.state == nil ? .off("no ticket selected") : .on },
        .init(.abort, "X", "abort the running stage", .item, weight: 45, risk: .destructive, symbol: "stop") { $0.running ? .on : .off("nothing is running") },
        .init(.post, "ctrl+p", "post these questions at the source", .item, risk: .confirm, symbol: "paperplane") { $0.state == .gate ? .on : .off("no question waits") },
        .init(.resumeAll, "x P", "resume every paused ticket", .app, weight: 5, symbol: "arrow.clockwise", word: "resume all"),
        .init(.up, "k / up", "previous ticket", .move, weight: 20, word: "up"),
        .init(.down, "j / down", "next ticket", .move, weight: 20, word: "down"),
        .init(.first, "gg", "first ticket in the column", .move, weight: 10, word: "first"),
        .init(.last, "G", "last ticket in the column", .move, weight: 10, word: "last"),
        .init(.jump, "1-8", "jump to that column", .move, weight: 10, word: "column"),
        .init(.byStage, "gs", "order columns by stage", .filter, weight: 10, command: "group", word: "by stage"),
        .init(.byRepo, "gr", "order columns by repo", .filter, weight: 10, word: "by repo") { $0.running ? .off("one repository") : .on },
        .init(.fold, "zc", "fold the focused column", .filter, weight: 10, command: "fold", word: "fold"),
        .init(.filter, "/", "filter by title, id or repo", .filter, weight: 65, command: "filter", word: "filter"),
        .init(.needsYou, "] / tab", "next ticket that needs you", .move, weight: 58, word: "needs you"),
    ]
}

/// The views' keys under a surface: its D is the Digest only where nothing above binds D.
enum DemoViews: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable { case floor, delete }
    static let scope = KeyScope.views
    static let bindings: [KeyBinding<Action, Bool>] = [
        .init(.floor, "F", "Floor", .views, weight: 20, command: "floor", word: "Floor"),
        .init(.delete, "d / D", "Digest", .views, weight: 20, word: "Digest"),
    ]
}
