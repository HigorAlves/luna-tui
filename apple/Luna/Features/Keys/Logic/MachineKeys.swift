import Foundation

// Machine mode's keys, as data (the plan's "Harness views" row): each view's
// own, then what every one of them shares (`MachineListKeys`). x is ignore in
// Tickets and Compliance; elsewhere it is the actions menu.

/// What stops any act: the machine is away, or is still answering about this item.
struct MachineStop: Hashable, Sendable {
    var reason: String?
    static let none = MachineStop()

    /// Why a key is off: nothing picked, the machine, then the key's own reason.
    func off(_ picked: Bool, _ noun: String, _ own: String? = nil) -> KeyAvailability {
        if !picked { return .off("no \(noun) picked") }
        if let reason { return .off(reason) }
        return own.map(KeyAvailability.off) ?? .on
    }

    /// For a key that needs nothing picked.
    var alone: KeyAvailability { reason.map(KeyAvailability.off) ?? .on }
}

enum BacklogKeys: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable { case promote, bump, decline, refresh }
    struct Facts: Hashable, Sendable {
        var picked = false
        var hold = MachineStop.none
        /// What it waits for, in the machine's words.
        var waitsFor: String?
        var offline: String?
        static let fixtures = [Facts(), Facts(picked: true), Facts(picked: true, waitsFor: "waits for b2"), Facts(picked: true, hold: .init(reason: "the Harness can't be reached"), offline: "the Harness can't be reached")]
    }
    static let scope = KeyScope.backlog
    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.promote, "p", "promote: make it a ticket", .item, weight: 90, symbol: "arrow.up.square", word: "promote") { $0.hold.off($0.picked, "item", $0.waitsFor) },
        .init(.bump, "b", "bump: one more report of it", .item, weight: 85, symbol: "plus.square", word: "bump") { $0.hold.off($0.picked, "item") },
        .init(.decline, "d", "decline: drop it from the backlog", .item, weight: 80, risk: .destructive, symbol: "trash", word: "decline") { $0.hold.off($0.picked, "item") },
        .init(.refresh, "R", "read the backlog again", .app, weight: 60, word: "refresh") { $0.offline.map(KeyAvailability.off) ?? .on },
    ]
}

enum MachineTicketKeys: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable { case approve, edit, ignore, card, schedule, refresh }
    struct Facts: Hashable, Sendable {
        var picked = false
        var hold = MachineStop.none
        /// Why its draft takes no tap; nil when one waits.
        var draftOff: String? = "no draft waiting on it"
        /// Why its text can't be another; nil when it can.
        var editOff: String?
        /// A draft that makes tickets says so in the key.
        var splits = false
        var carded = false
        var offline: String?
        static let fixtures = [Facts(), Facts(picked: true), Facts(picked: true, draftOff: nil), Facts(picked: true, draftOff: nil, editOff: "a split can't be edited", splits: true, carded: true),
                               Facts(picked: true, hold: .init(reason: "the Harness is still answering"), draftOff: nil, offline: "the Harness can't be reached")]
    }
    static let scope = KeyScope.tickets
    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.approve, "a", "approve: post the waiting draft", .item, weight: 90, risk: .confirm, symbol: "paperplane", word: "approve") { f in f.splits ? .hidden : f.hold.off(f.picked, "ticket", f.draftOff) },
        .init(.approve, "a", "approve: create the split's tickets", .item, weight: 90, risk: .confirm, symbol: "paperplane", word: "approve") { f in f.splits ? f.hold.off(f.picked, "ticket", f.draftOff) : .hidden },
        .init(.edit, "e", "edit: post your own text instead…", .item, weight: 85, symbol: "pencil", word: "edit") { $0.hold.off($0.picked, "ticket", $0.draftOff ?? $0.editOff) },
        .init(.ignore, "x", "ignore: keep the draft, never post it", .item, weight: 80, symbol: "nosign", word: "ignore") { $0.hold.off($0.picked, "ticket", $0.draftOff) },
        .init(.card, "c", "card: make a board ticket from it", .item, weight: 75, symbol: "plus.rectangle", word: "card") { $0.hold.off($0.picked, "ticket", $0.carded ? "it has one" : nil) },
        .init(.schedule, "s", "schedule: to the backlog, by score", .item, weight: 70, symbol: "tray.and.arrow.down", word: "schedule") { $0.hold.off($0.picked, "ticket") },
        .init(.refresh, "R", "read the tickets again", .app, weight: 60, word: "refresh") { $0.offline.map(KeyAvailability.off) ?? .on },
    ]
}

enum ComplianceKeys: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable { case approve, edit, ignore, repo, lineDown, lineUp, refresh }
    struct Facts: Hashable, Sendable {
        var picked = false
        var hold = MachineStop.none
        var waiting = false
        var repoOff: String? = "only a questionnaire has a repository to pick"
        var offline: String?
        static let fixtures = [Facts(), Facts(picked: true), Facts(picked: true, waiting: true), Facts(picked: true, waiting: true, repoOff: nil),
                               Facts(picked: true, hold: .init(reason: "the Harness can't be reached"), waiting: true, offline: "the Harness can't be reached")]
        fileprivate var draftOff: String? { waiting ? nil : "nothing waiting on it" }
    }
    static let scope = KeyScope.compliance
    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.approve, "a", "approve: push the draft to its target", .item, weight: 90, risk: .confirm, symbol: "paperplane", word: "approve") { $0.hold.off($0.picked, "draft", $0.draftOff) },
        .init(.edit, "e", "edit: change the text, then tap again…", .item, weight: 85, symbol: "pencil", word: "edit") { $0.hold.off($0.picked, "draft", $0.draftOff) },
        .init(.ignore, "x", "ignore: keep the draft, never post it", .item, weight: 80, symbol: "nosign", word: "ignore") { $0.hold.off($0.picked, "draft", $0.draftOff) },
        .init(.repo, "p", "repo: answer from another wiki", .item, weight: 75, risk: .confirm, symbol: "book", word: "other wiki") { $0.hold.off($0.picked, "draft", $0.repoOff) },
        .init(.lineDown, "J", "scroll the text down a line", .move, weight: 25, word: "line down") { $0.picked ? .on : .off("no draft picked") },
        .init(.lineUp, "K", "scroll the text up a line", .move, weight: 24, word: "line up") { $0.picked ? .on : .off("no draft picked") },
        .init(.refresh, "r", "read the drafts again", .app, weight: 60, word: "refresh") { $0.offline.map(KeyAvailability.off) ?? .on },
    ]
}

enum EconomyKeys: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable { case drop, approve, restore, refresh, importRuns }
    struct Facts: Hashable, Sendable {
        var picked = false
        var hold = MachineStop.none
        var dropOff: String?
        var approveOff: String?
        var restoreOff: String?
        /// Why past runs can't be imported; nil when they can.
        var importOff: String?
        var offline: String?
        static let fixtures = [Facts(), Facts(picked: true), Facts(picked: true, dropOff: "only a candidate or active fact", approveOff: "only on a proposed tool", restoreOff: "only on a masked or proposed tool"),
                               Facts(picked: true, hold: .init(reason: "the Harness can't be reached"), importOff: "no repository picked", offline: "the Harness can't be reached")]
    }
    static let scope = KeyScope.economy
    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.drop, "d", "drop: the fact is wrong", .item, weight: 90, risk: .destructive, symbol: "trash", word: "drop") { $0.hold.off($0.picked, "row", $0.dropOff) },
        .init(.approve, "a", "approve: the pack's proposed tool mask", .item, weight: 85, risk: .confirm, symbol: "checkmark", word: "approve") { $0.hold.off($0.picked, "row", $0.approveOff) },
        .init(.restore, "r", "restore: bring the tool back", .item, weight: 80, symbol: "arrow.uturn.backward", word: "restore") { $0.hold.off($0.picked, "row", $0.restoreOff) },
        .init(.refresh, "R", "read the economy again", .app, weight: 60, word: "refresh") { $0.offline.map(KeyAvailability.off) ?? .on },
        .init(.importRuns, "I", "import past runs", .app, weight: 50, word: "import") { f in (f.offline ?? f.importOff).map(KeyAvailability.off) ?? .on },
    ]
}

enum FloorKeys: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable { case next, previous, refresh, approveBase }
    struct Facts: Hashable, Sendable {
        var repos = 0
        var focused = false
        /// A base image waits there for approval.
        var waits = false
        var hold = MachineStop.none
        var offline: String?
        static let fixtures = [Facts(), Facts(repos: 2), Facts(repos: 2, focused: true), Facts(repos: 2, focused: true, waits: true),
                               Facts(repos: 2, focused: true, waits: true, hold: .init(reason: "the Harness can't be reached"), offline: "the Harness can't be reached")]
    }
    static let scope = KeyScope.floor
    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.next, "tab", "focus the next repository", .move, weight: 70, word: "next repo") { $0.repos > 0 ? .on : .off("the Harness knows no repository") },
        .init(.previous, "shift+tab", "focus the repository before", .move, weight: 20, word: "repo before") { $0.repos > 0 ? .on : .off("the Harness knows no repository") },
        .init(.approveBase, "A", "approve the waiting base image", .gate, weight: 80, risk: .confirm, symbol: "shippingbox", word: "approve base") { f in
            if !f.focused { return .off("focus a repository first (⇥)") }
            return f.waits ? f.hold.alone : .off("that repository has no base waiting")
        },
        .init(.refresh, "R", "read the numbers again", .app, weight: 60, word: "refresh") { $0.offline.map(KeyAvailability.off) ?? .on },
    ]
}

/// The Running view's: what runs now, one row a ticket.
enum RunningKeys: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable { case log }
    struct Facts: Hashable, Sendable {
        var picked = false
        static let fixtures = [Facts(), Facts(picked: true)]
    }
    static let scope = KeyScope.running
    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.log, "L", "open its live log", .item, weight: 90, symbol: "text.alignleft", word: "log") { $0.picked ? .on : .off("pick a running ticket first") },
    ]
}

/// The plan's table has no row for Repos: its acts are in the x menu, under a letter each.
enum RepoKeys: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable { case setUp, check, prove, propose, refresh }
    struct Facts: Hashable, Sendable {
        var picked = false
        var hold = MachineStop.none
        var proving = false
        var offline: String?
        static let fixtures = [Facts(), Facts(picked: true), Facts(picked: true, proving: true), Facts(picked: true, hold: .init(reason: "the Harness can't be reached"), offline: "the Harness can't be reached")]
    }
    static let scope = KeyScope.repos
    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.setUp, "x s", "set up: propose its luna.yaml", .item, weight: 90, command: "setup", risk: .confirm, symbol: "wand.and.sparkles", word: "set up") { $0.hold.off($0.picked, "repository") },
        .init(.prove, "x p", "prove its luna.yaml in a clone", .item, weight: 80, symbol: "checkmark.shield", word: "prove") { $0.hold.off($0.picked, "repository", $0.proving ? "a proof is running" : nil) },
        .init(.check, "x c", "check a luna.yaml's text…", .item, weight: 70, symbol: "text.magnifyingglass", word: "check") { $0.offline.map(KeyAvailability.off) ?? .on },
        .init(.propose, "x e", "propose engines from scorecards…", .item, weight: 60, symbol: "chart.bar", word: "propose") { $0.hold.off($0.picked, "repository") },
        .init(.refresh, "R", "read the repositories again", .app, weight: 60, word: "refresh") { $0.offline.map(KeyAvailability.off) ?? .on },
    ]
}

enum DesignReportKeys: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable { case card }
    struct Facts: Hashable, Sendable {
        var picked = false
        var hold = MachineStop.none
        static let fixtures = [Facts(), Facts(picked: true), Facts(picked: true, hold: .init(reason: "the Harness can't be reached"))]
    }
    static let scope = KeyScope.design
    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.card, "c", "card: make a ticket from the report", .item, weight: 90, risk: .confirm, symbol: "plus.rectangle", word: "card") { $0.hold.off($0.picked, "report") },
    ]
}

/// What every Machine view shares, under its own keys.
enum MachineListKeys: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable {
        case up, down, first, last, halfDown, halfUp, before, after, find, open, clear
        case floor, running, backlog, tickets, economy, compliance
    }
    struct Facts: Hashable, Sendable {
        var rows = 0
        var finds = true
        /// What ↩ opens; nil: nothing.
        var opens: String?
        var clears = false
        static let fixtures = [Facts(), Facts(rows: 3, opens: "open its log", clears: true), Facts(rows: 3, finds: false)]
    }
    static let scope = KeyScope.views
    private static func walks(_ f: Facts) -> KeyAvailability { f.rows > 0 ? .on : .off("nothing in the list") }
    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.down, "j / down", "next row", .move, weight: 30, word: "next") { walks($0) },
        .init(.up, "k / up", "row before", .move, weight: 29, word: "before") { walks($0) },
        .init(.first, "gg", "first row", .move, weight: 10, word: "first") { walks($0) },
        .init(.last, "G", "last row", .move, weight: 10, word: "last") { walks($0) },
        .init(.halfDown, "ctrl+d / pagedown", "half a page down", .move, weight: 5, word: "page down") { walks($0) },
        .init(.halfUp, "ctrl+u / pageup", "half a page up", .move, weight: 5, word: "page up") { walks($0) },
        .init(.open, "enter", "open the log of what runs", .move, weight: 40, word: "open log") { $0.opens == nil ? .hidden : .on },
        .init(.find, "/", "find in the list", .filter, weight: 45, word: "find") { $0.finds ? .on : .off("nothing to find here") },
        .init(.clear, "esc", "let go of what is picked", .move, weight: 8, word: "let go") { $0.clears ? .on : .hidden },
        .init(.before, "h / left", "the view before", .views, weight: 9, word: "view before"),
        .init(.after, "l / right", "the next view", .views, weight: 9, word: "next view"),
        .init(.floor, "F", "Floor", .views, weight: 6, command: "floor", word: "Floor"),
        .init(.running, "U", "Running", .views, weight: 6, command: "running", word: "Running"),
        .init(.backlog, "B", "Backlog", .views, weight: 6, command: "backlog", word: "Backlog"),
        .init(.tickets, "K", "Tickets", .views, weight: 6, command: "tickets", word: "Tickets"),
        .init(.economy, "$", "Economy", .views, weight: 6, command: "economy", word: "Economy"),
        .init(.compliance, "M", "Compliance", .views, weight: 6, command: "compliance", word: "Compliance"),
    ]
}

/// The log viewer's, in its own sheet. The plan's table has no row for it.
enum RunLogKeys: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable { case pause, find, next, previous, copy, first, last, close }
    struct Facts: Hashable, Sendable {
        var lines = 0
        var matches = 0
        var paused = false
        var ended = false
        static let fixtures = [Facts(), Facts(lines: 4), Facts(lines: 4, matches: 2, paused: true), Facts(lines: 4, ended: true)]
    }
    static let scope = KeyScope.log
    private static func text(_ f: Facts) -> KeyAvailability { f.lines > 0 ? .on : .off("nothing in the log yet") }
    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.pause, "space", "pause", .app, weight: 90, word: "pause") { $0.ended ? .off("the run ended") : $0.paused ? .hidden : .on },
        .init(.pause, "space", "follow again", .app, weight: 90, word: "follow") { !$0.ended && $0.paused ? .on : .hidden },
        .init(.find, "/", "find in the log", .filter, weight: 80, word: "find") { text($0) },
        .init(.next, "n", "next match", .filter, weight: 60, word: "next") { $0.matches > 0 ? .on : .off("nothing found") },
        .init(.previous, "N", "match before", .filter, weight: 55, word: "before") { $0.matches > 0 ? .on : .off("nothing found") },
        .init(.copy, "c", "copy the log", .app, weight: 50, word: "copy") { text($0) },
        .init(.first, "gg", "the first line", .move, weight: 10, word: "first") { text($0) },
        .init(.last, "G", "the last line", .move, weight: 10, word: "last") { text($0) },
        .init(.close, "esc", "close", .move, weight: 20, word: "close"),
    ]
}
