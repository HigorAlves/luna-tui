import Foundation

/// What the Inbox's chat tabs (Slack's, `InboxSlack`; Teams', `InboxTeams`)
/// share, pure: the priority's badge, the row's clock, an author's tile
/// colour, a list group, where the selection lands when a row leaves, a
/// message's time, the foot's Make a ticket or Open ticket, Snooze's rows,
/// the sidebar's line. Each tab's own words stay in its own type.
enum InboxChat {
    // MARK: - The badge

    /// The priority's badge, as drawn: P0 solid red, P1 red tint, P2 grey, P3 a fainter grey.
    struct Badge: Equatable, Sendable {
        enum Style: Equatable, Sendable { case solid, tint, grey, faint }
        let label: String
        let style: Style
    }

    nonisolated static func badge(_ p: ChatPriority?) -> Badge? {
        guard let p else { return nil }
        let style: Badge.Style = switch p {
        case .p0: .solid
        case .p1: .tint
        case .p2: .grey
        case .p3: .faint
        }
        return Badge(label: p.label, style: style)
    }

    // MARK: - The clock

    /// The row's right side: "12 m over" (red), "due in 6 m" (amber, the
    /// clock's last fifth: Teams'), "in 41 m" (grey), or quiet words with no
    /// pill ("you replied 2 h ago", "no reply needed").
    struct Clock: Equatable, Sendable {
        enum Tone: Equatable, Sendable { case over, soon, due, quiet }
        let text: String
        let tone: Tone
    }

    // MARK: - The tile

    /// A person's tile colour: one of eight, the same for them every time; an app's grey.
    nonisolated static let avatarHues = ["#E17B52", "#5B8DEF", "#14C37C", "#A47A52", "#7C5CFF", "#D6578E", "#2EA3B8", "#C9922E"]
    nonisolated static let appHue = "#8A8A94"

    nonisolated static func avatarHex(id: String, isApp: Bool) -> String {
        guard !isApp else { return appHue }
        // FNV-1a over the id: stable across launches (Hasher is seeded per run), spread over the eight.
        let h = id.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        return avatarHues[Int(h % UInt32(avatarHues.count))]
    }

    // MARK: - The list

    /// One of the list's groups: its heading, its rows; the settled one folds.
    struct Group<Item: Identifiable & Equatable>: Identifiable, Equatable where Item.ID == String {
        let id: String
        let title: String
        /// After the title, in regular weight: "(app posts, muted channels)".
        var detail: String? = nil
        let items: [Item]
        /// Settled by your rules: its heading only until you open it.
        var folds = false
        var open = true
    }

    /// The rows ↑↓ walk: every one shown, in order.
    nonisolated static func ids<Item>(_ groups: [Group<Item>]) -> [String] {
        groups.filter(\.open).flatMap { $0.items.map(\.id) }
    }

    /// The row the selection lands on once the picked one left (replied,
    /// done, snoozed): the one that took its place, else the one before it.
    nonisolated static func next(after gone: String?, in before: [String], now ids: [String]) -> String? {
        guard !ids.isEmpty else { return nil }
        if let gone, ids.contains(gone) { return gone }
        guard let gone, let i = before.firstIndex(of: gone) else { return ids.first }
        for id in before[(i + 1)...] where ids.contains(id) { return id }
        for id in before[..<i].reversed() where ids.contains(id) { return id }
        return ids.first
    }

    // MARK: - The thread

    /// A message's time: "09:12" today, "Yesterday 09:12", else "Oct 30 09:12".
    nonisolated static func time(_ at: Date, now: Date, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        let clock = f.string(from: at)
        if calendar.isDate(at, inSameDayAs: now) { return clock }
        if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(at, inSameDayAs: y) { return "Yesterday \(clock)" }
        f.dateFormat = "MMM d"
        return "\(f.string(from: at)) \(clock)"
    }

    /// The model's draft, when Sort the rest wrote one: shown in the box as a suggestion you can clear.
    nonisolated static func suggestion(_ triage: ChatTriage?) -> String? {
        guard let d = triage?.draft?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty else { return nil }
        return d
    }

    // MARK: - The reply box's key

    /// ⌘↩ sends only from the reply field itself, while it has the cursor
    /// and something can be sent: never from the list, the thread or
    /// anywhere else in the window. A row picked fills its box with the
    /// model's draft as a suggestion; it is posted only by your press in the
    /// box (or the button), never by a ⌘↩ meant for something else.
    nonisolated static func sendsOnKey(command: Bool, fieldFocused: Bool, blocker: String?) -> Bool {
        command && fieldFocused && blocker == nil
    }

    /// Whether the reply box may hold the cursor it was just given: only from the
    /// user's own ask (Reply's key or button), a click in it, or Tab moving the
    /// keyboard's focus to it (keyboard-only and Full Keyboard Access users reach
    /// it that way). A focus nobody asked for (AppKit's first field as a window
    /// shows) is handed back, so the list keeps its keys until the user goes to the box.
    nonisolated static func takesCursor(asked: Bool, click: Bool, tab: Bool = false) -> Bool { asked || click || tab }

    // MARK: - The foot

    /// Make a ticket, or the ticket it made while that is still on the board.
    enum Ticket: Equatable, Sendable {
        /// "→ luna-notch Intake, the thread linked".
        case make(line: String)
        /// "LUNA-49 · in Intake": Open ticket.
        case open(UUID, line: String)
    }

    /// Open ticket's line, while the item's ticket is on the board; nil once
    /// it's gone. The item's link is this Mac's, the board is iCloud's: a
    /// ticket another Mac made from the same item is found by what it stands
    /// for (`externalRef`, "slack:<item>", "teams:<item>"), so Make a ticket
    /// is never offered twice.
    nonisolated static func openTicket(_ id: UUID?, ref: String? = nil, board: Board) -> Ticket? {
        let linked = id.flatMap { id in board.tasks.first { $0.id == id } }
        let byRef = ref.flatMap { ticket(ref: $0, in: board) }
        guard let t = linked ?? byRef else { return nil }
        let id = t.id
        let stage = BoardLogic.stage(of: t)
        return .open(id, line: "\(ticketName(t, board: board)) · " + (t.isDone ? "done" : "in \(stage.name)"))
    }

    /// The board's ticket standing for an item, made here or on another Mac.
    nonisolated static func ticket(ref: String, in board: Board) -> BoardTask? {
        board.tasks.first { $0.externalRef == ref }
    }

    /// "LUNA-49", else the title in quotes.
    nonisolated static func ticketName(_ t: BoardTask, board: Board) -> String {
        board.displayId(of: t) ?? "“\(t.title)”"
    }

    /// Snooze's four, as the engine times them, with when each ends.
    struct SnoozeRow: Equatable, Identifiable, Sendable {
        let id: String
        let title: String
        let detail: String
        let until: Date
    }

    nonisolated static func snoozeRows(now: Date, calendar: Calendar = .current) -> [SnoozeRow] {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        return ChatItems.snoozeOptions(now: now, calendar: calendar).map { o in
            f.dateFormat = calendar.isDate(o.until, inSameDayAs: now) ? "HH:mm" : "EEE HH:mm"
            return SnoozeRow(id: o.label, title: o.label, detail: "until " + f.string(from: o.until), until: o.until)
        }
    }

    /// "12 m ago", for the offline card.
    nonisolated static func ago(_ at: Date?, now: Date) -> String? {
        at.map { ChatWords.span(now.timeIntervalSince($0)) + " ago" }
    }

    /// "Slack refused the token (invalid_auth)." The offline card's line.
    nonisolated static func failedLine(_ why: String, readAgo: String?) -> String {
        let r = why.hasSuffix(".") ? why : why + "."
        return r + (readAgo.map { " The list shows what was read \($0)." } ?? "")
    }

    // MARK: - Keys

    /// A chat tab's keys: ↑↓ walk the rows, R the reply box, T Make a
    /// ticket, D Done, S Snooze, O open in the tool, esc lets go. ⌘↩ sends,
    /// only from the box itself (`sendsOnKey`).
    enum Key: Equatable, Sendable { case up, down, reply, ticket, done, snooze, open, close }

    nonisolated static func key(for key: BoardKeys.Key, command: Bool = false, control: Bool = false, option: Bool = false) -> Key? {
        guard !command, !control, !option else { return nil }
        switch key {
        case .up: return .up
        case .down: return .down
        case .escape: return .close
        case .character(let c):
            switch c.lowercased() {
            case "r": return .reply
            case "t": return .ticket
            case "d": return .done
            case "s": return .snooze
            case "o": return .open
            default: return nil
            }
        default: return nil
        }
    }

    // MARK: - The sidebar's foot

    struct Foot: Equatable, Sendable {
        enum Tone: Equatable, Sendable { case live, down, off }
        let text: String
        let tone: Tone
        let help: String
    }
}
