import Foundation

/// Jira's keys on the registry: o c n t R and ↩, the walk and / as everywhere.
/// Esc is the window's.
enum JiraSurface: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable { case up, down, search, open, comment, newIssue, ticket, importIssue, refresh }

    struct Facts: Hashable, Sendable {
        /// An issue is picked, and shown.
        var hasPick = true
        /// An open ticket carries it, or one did.
        var hasTicket = false
        /// Why nothing can be sent now.
        var offline: String?
        /// Why this issue takes no comment, or no import, in the machine's words.
        var commentOff: String?
        var importOff: String?
        /// Why no issue can be made.
        var newOff: String?
        var isReading = false

        static let fixtures: [Facts] = [false, true].flatMap { pick in
            [false, true].flatMap { ticket in
                [nil, "The Harness can't be reached."].map { offline in
                    Facts(hasPick: pick, hasTicket: ticket, offline: offline, newOff: pick ? nil : "no project is set up for Jira", isReading: ticket)
                }
            }
        } + [Facts(commentOff: "acme refused its token", importOff: "An open ticket already holds it.")]
    }

    static let scope = KeyScope.jira
    private static let none = "no issue selected"

    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.ticket, "t / enter", "open its ticket", .item, weight: 80, symbol: "rectangle.split.3x1", word: "ticket") { $0.hasPick && $0.hasTicket ? .on : .hidden },
        .init(.importIssue, "enter", "import…", .item, weight: 80, symbol: "square.and.arrow.down", word: "import") { f in
            guard f.hasPick else { return .off(none) }
            guard !f.hasTicket else { return .hidden }
            return (f.offline ?? f.importOff).map(KeyAvailability.off) ?? .on
        },
        .init(.ticket, "t", "open its ticket", .item, weight: 20, symbol: "rectangle.split.3x1", word: "ticket") { f in
            f.hasPick && f.hasTicket ? .hidden : .off(f.hasPick ? "no ticket carries it" : none)
        },
        .init(.open, "o", "open in Jira", .item, weight: 70, symbol: "arrow.up.right", word: "open") { $0.hasPick ? .on : .off(none) },
        .init(.comment, "c", "comment in Jira…", .item, weight: 60, symbol: "text.bubble", word: "comment") { f in
            guard f.hasPick else { return .off(none) }
            return (f.offline ?? f.commentOff).map(KeyAvailability.off) ?? .on
        },
        .init(.newIssue, "n", "new issue…", .app, weight: 50, word: "new issue") { f in (f.offline ?? f.newOff).map(KeyAvailability.off) ?? .on },
        .init(.refresh, "R", "read Jira again", .app, weight: 40, word: "refresh") { $0.isReading ? .off("reading now") : .on },
        .init(.search, "/", "find by key or text", .filter, weight: 30, word: "find"),
        .init(.down, "j / down", "next issue", .move, weight: 12, word: "down"),
        .init(.up, "k / up", "previous issue", .move, weight: 11, word: "up"),
    ]
}
