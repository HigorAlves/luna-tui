import Foundation

/// Settings → Machine → Projects' keys: a row picked with j/k, opened with o or ↩, a project added with n.
enum ProjectListKeys: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable { case add, open, up, down }

    struct Facts: Hashable, Sendable {
        var picked = true
        var hasRows = true
        /// Off with the reason while the machine can't be reached.
        var off: String? = nil
    }

    static let scope = KeyScope.projects

    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.add, "n", "add a project", .item, weight: 90, symbol: "plus", word: "add") { f in f.off.map(KeyAvailability.off) ?? .on },
        .init(.open, "o / enter", "open its settings", .item, weight: 85, symbol: "slider.horizontal.3", word: "open") { f in
            f.picked ? .on : .off("no project is picked")
        },
        .init(.up, "k / up", "previous project", .move, weight: 30, word: "up") { $0.hasRows ? .on : .off("there is no project") },
        .init(.down, "j / down", "next project", .move, weight: 31, word: "down") { $0.hasRows ? .on : .off("there is no project") },
    ]
}

/// A project's modal: 1–9 its tabs; Import from luna.yaml and Reset to defaults each ask first and take y alone.
enum ProjectSheetKeys: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable { case tab, importFile, reset }

    struct Facts: Hashable, Sendable {
        /// Why nothing can be changed: not read yet, saving, the machine away.
        var off: String? = nil
        /// An edit not saved: Import and Reset would drop it.
        var isDirty = false
    }

    static let scope = KeyScope.project

    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.tab, "1-9", "that tab", .move, weight: 10, word: "tab"),
        .init(.importFile, "I", "import its luna.yaml again", .item, weight: 60, risk: .destructive, symbol: "square.and.arrow.down", word: "import") { f in
            f.off.map(KeyAvailability.off) ?? (f.isDirty ? .off("save or discard your change first") : .on)
        },
        .init(.reset, "R", "reset to the Harness's defaults", .item, weight: 50, risk: .destructive, symbol: "arrow.counterclockwise", word: "reset") { f in
            f.off.map(KeyAvailability.off) ?? (f.isDirty ? .off("save or discard your change first") : .on)
        },
    ]
}

/// A project as its prompt names it: "acme/app".
struct ProjectTarget: KeyTarget {
    let id: String
    let name: String
    static let many = "projects"
}

/// A project's secret as its removal names it.
struct ProjectSecretTarget: KeyTarget {
    let project: String
    let name: String
    static let many = "secrets"
}

extension ProjectListKeys {
    /// The keycap a button shows, from the registry: "n".
    static func keycap(_ action: Action) -> String { bindings.first { $0.action == action }.map { KeySequence.keycap($0.keys) } ?? "" }
}

extension ProjectSheetKeys {
    static func keycap(_ action: Action) -> String { bindings.first { $0.action == action }.map { KeySequence.keycap($0.keys) } ?? "" }
}
