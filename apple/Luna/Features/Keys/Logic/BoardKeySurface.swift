import Foundation

/// The machine's board: moving in it, marks, filters and what it opens. A ticket's own keys are `TicketGateKeys`.
enum BoardKeySurface: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable {
        case left, right, down, up, first, last, halfDown, halfUp, column, needsNext, needsPrevious, open
        case new, edit, issue, today
        case find, onlyMine, onlyRepo, byStage, byRepo, byAge, byToday, fold, unfold, foldOthers
        case mark, markColumn, clear
    }

    struct Facts: Equatable, Sendable {
        var ticket = TicketKeyFacts()
        var isEmpty = false
        var needsYou = 0
        var editable = true
    }

    static let scope = KeyScope.board
    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.left, "h / left", "previous column", .move, weight: 20, word: "left"),
        .init(.right, "l / right", "next column", .move, weight: 20, word: "right"),
        .init(.down, "j / down", "next ticket", .move, weight: 21, word: "down"),
        .init(.up, "k / up", "previous ticket", .move, weight: 21, word: "up"),
        .init(.first, "gg", "first ticket in the column", .move, word: "first"),
        .init(.last, "G", "last ticket in the column", .move, word: "last"),
        .init(.halfDown, "ctrl+d", "half a column down", .move, word: "half down"),
        .init(.halfUp, "ctrl+u", "half a column up", .move, word: "half up"),
        .init(.column, "1-8", "jump to that column", .move, weight: 15, word: "column"),
        .init(.needsNext, "tab / ]", "next ticket that needs you", .move, weight: 35, word: "needs you") { $0.needsYou > 0 ? .on : .off("nothing needs you") },
        .init(.needsPrevious, "[", "previous ticket that needs you", .move, word: "before it") { $0.needsYou > 0 ? .on : .off("nothing needs you") },
        .init(.open, "enter", "open the ticket", .move, weight: 80, command: "open", word: "open") { $0.ticket.ticket == nil ? .off("no ticket selected") : .on },
        .init(.new, "n", "new ticket", .item, weight: 70, command: "new", symbol: "plus") { $0.ticket.offline.map { .off($0) } ?? .on },
        .init(.edit, "e", "edit title, description, criteria", .item, weight: 60, symbol: "pencil") { $0.ticket.needs($0.editable, or: "it can't be edited now") },
        .init(.issue, "o", "open the linked issue", .item, weight: 46, symbol: "arrow.up.right.square") { f in
            f.ticket.ticket == nil ? .off("no ticket selected") : f.ticket.hasIssue ? .on : .off("no issue linked")
        },
        .init(.today, "t", "to Today", .item, weight: 40, symbol: "sun.max") { $0.ticket.needs() },
        .init(.find, "/", "filter by title, id or repository", .filter, weight: 30, command: "filter", word: "find"),
        .init(.onlyMine, "!", "only the tickets that need you", .filter, word: "needs you"),
        .init(.onlyRepo, "@", "only this ticket's project", .filter, word: "project") { $0.ticket.ticket == nil ? .off("no ticket selected") : .on },
        .init(.byStage, "gs", "by stage", .filter, command: "group", word: "by stage"),
        .init(.byRepo, "gr", "by project", .filter, command: "group", word: "by project"),
        .init(.byAge, "ga", "oldest first", .filter, command: "group", word: "by age"),
        .init(.byToday, "gt", "Today", .filter, word: "Today"),
        .init(.fold, "zc", "fold the focused column", .filter, command: "fold", word: "fold"),
        .init(.unfold, "zo", "unfold the focused column", .filter, command: "unfold", word: "unfold"),
        .init(.foldOthers, "zz", "fold every column but this one", .filter, word: "fold others"),
        .init(.mark, "v", "mark it; a X d w act on marks", .marks) { $0.ticket.ticket == nil ? .off("no ticket selected") : .on },
        .init(.markColumn, "V", "mark the whole column", .marks) { $0.isEmpty ? .off("no tickets here") : .on },
        .init(.clear, "esc", "clear the filter and the marks", .app, word: "clear"),
    ]
}

/// The views a letter opens from the board.
enum BoardViewKeys: KeySurface {
    enum Action: CaseIterable, Hashable, Sendable { case floor, inbox, digest, pulls, backlog, economy, tickets, compliance, slack }

    struct Facts: Equatable, Sendable {
        /// A machine is connected and set up.
        var machine = false
        var slack = false
        var git = true
        var digest = false
    }

    static let scope = KeyScope.views
    private static let off = "Connect a Harness first"
    static let bindings: [KeyBinding<Action, Facts>] = [
        .init(.floor, "F", "Floor", .views, command: "floor", word: "Floor") { $0.machine ? .on : .off(off) },
        .init(.inbox, "I", "Inbox", .views, weight: 25, command: "inbox", word: "Inbox"),
        .init(.digest, "D", "Digest", .views, command: "digest", word: "Digest") { $0.digest ? .on : .off("the digest is in the Inbox once the Harness keeps it") },
        .init(.pulls, "P", "Pulls", .views, command: "prs", word: "Pulls") { $0.git ? .on : .off("GitHub isn't set up") },
        .init(.backlog, "B", "Backlog", .views, command: "backlog", word: "Backlog") { $0.machine ? .on : .off(off) },
        .init(.economy, "$", "Economy", .views, command: "economy", word: "Economy") { $0.machine ? .on : .off(off) },
        .init(.tickets, "K", "Tickets", .views, command: "tickets", word: "Tickets") { $0.machine ? .on : .off(off) },
        .init(.compliance, "M", "Compliance", .views, command: "compliance", word: "Compliance") { $0.machine ? .on : .off(off) },
        .init(.slack, "S", "Slack", .views, command: "slack", word: "Slack") { $0.slack ? .on : .off("Slack isn't set up") },
    ]
}
