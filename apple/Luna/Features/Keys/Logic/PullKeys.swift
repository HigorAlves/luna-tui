import Foundation

/// Git's keys: luna-tui's Pulls, as data. Merge and Close ask, and only y answers.
enum PullKeys: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable {
        case merge, fixCI, review, threads, close, open, clone
        case up, down, first, last, halfDown, halfUp, nextSplit, previousSplit, split, allRepos
        case find, filter, everyRepo, refresh
    }

    struct Facts: Hashable, Sendable {
        /// Why each action is off on the one picked; nil when none is.
        var off: [GitAction: String]? = [:]
        /// Why its repository can't be cloned.
        var cloneOff: String?
        var filtered = false
        var refreshing = false
        /// The machine's all-list was read.
        var hasAll = true
        /// One or more rows are shown.
        var hasRows = true
    }

    static let scope = KeyScope.pulls

    /// The splits 1 to 7 jump to, in the sidebar's order.
    static let views: [GitView] = GitSplit.allCases.map(GitView.split) + [.allRepos]

    static let none = "no pull request is picked"

    private static func on(_ action: GitAction) -> @Sendable (Facts) -> KeyAvailability {
        { f in
            guard let off = f.off else { return .off(none) }
            return off[action].map(KeyAvailability.off) ?? .on
        }
    }

    private static let moves: @Sendable (Facts) -> KeyAvailability = { $0.hasRows ? .on : .off("no pull request is shown") }

    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.merge, "m", "merge, delete the branch", .item, weight: 90, risk: .destructive, symbol: GitAction.merge.symbol, word: "merge", when: on(.merge)),
        .init(.fixCI, "c", "fix CI: the Harness repairs the red run", .item, weight: 85, symbol: GitAction.fixCI.symbol, word: "fix CI", when: on(.fixCI)),
        .init(.review, "v", "review: drafts it, the verdict is yours", .item, weight: 84, symbol: GitAction.review.symbol, word: "review", when: on(.review)),
        .init(.threads, "t", "threads: the Harness answers every one", .item, weight: 83, symbol: GitAction.answerThreads.symbol, word: "threads", when: on(.answerThreads)),
        .init(.close, "X", "close without merging", .item, weight: 60, risk: .destructive, symbol: GitAction.close.symbol, word: "close", when: on(.close)),
        .init(.open, "o", "open on GitHub", .item, weight: 70, symbol: GitAction.openOnGitHub.symbol, word: "open", when: on(.openOnGitHub)),
        .init(.clone, "C", "clone its repository on the Harness", .item, weight: 50, risk: .confirm, symbol: "square.and.arrow.down", word: "clone") { f in
            f.off == nil ? .off(none) : f.cloneOff.map(KeyAvailability.off) ?? .on
        },
        .init(.up, "k / up", "up", .move, weight: 30, word: "up", when: moves),
        .init(.down, "j / down", "down", .move, weight: 31, word: "down", when: moves),
        .init(.first, "gg", "first", .move, weight: 8, word: "first", when: moves),
        .init(.last, "G", "last", .move, weight: 8, word: "last", when: moves),
        .init(.halfDown, "ctrl+d / pagedown", "half a page down", .move, weight: 7, word: "page down", when: moves),
        .init(.halfUp, "ctrl+u / pageup", "half a page up", .move, weight: 7, word: "page up", when: moves),
        .init(.previousSplit, "h / left", "previous split", .move, weight: 28, word: "previous"),
        .init(.nextSplit, "l / right", "next split", .move, weight: 29, word: "next"),
        .init(.split, "1-6", "that split, in the sidebar's order", .move, weight: 40, word: "split"),
        .init(.allRepos, "7", "all repos", .move, weight: 10, word: "all repos") { $0.hasAll ? .on : .off("the Harness hasn't listed every repository yet") },
        .init(.find, "/", "find a pull request", .filter, weight: 52, word: "find"),
        .init(.filter, "f", "show one repository", .filter, weight: 55, word: "repository"),
        .init(.everyRepo, "F", "show every repository again", .filter, weight: 54, word: "every repo") { $0.filtered ? .on : .off("no repository is picked") },
        .init(.refresh, "R", "read GitHub now", .app, weight: 45, word: "read now") { $0.refreshing ? .off("GitHub is being read") : .on },
    ]

    /// The key of a row's action, for its keycap.
    static func keycap(_ action: GitAction) -> String {
        let wanted: Action = switch action {
        case .merge: .merge
        case .fixCI: .fixCI
        case .review: .review
        case .answerThreads: .threads
        case .close: .close
        case .openOnGitHub: .open
        }
        return keys(wanted)
    }

    static func keys(_ action: Action) -> String { bindings.first { $0.action == action }.map { KeySequence.keycap($0.keys) } ?? "" }

    /// What a key does to a pull request; nil for the ones that don't act on it.
    static func action(_ action: Action) -> GitAction? {
        switch action {
        case .merge: .merge
        case .fixCI: .fixCI
        case .review: .review
        case .threads: .answerThreads
        case .close: .close
        case .open: .openOnGitHub
        default: nil
        }
    }

    /// The split `by` after the one shown; from a view that is none, the first or the last.
    static func step(from view: GitView, by: Int, hasAll: Bool) -> GitView {
        let views = hasAll ? Self.views : Self.views.filter { $0 != .allRepos }
        guard let i = views.firstIndex(of: view) else { return by > 0 ? views[0] : views[views.count - 1] }
        return views[(i + by + views.count) % views.count]
    }
}
