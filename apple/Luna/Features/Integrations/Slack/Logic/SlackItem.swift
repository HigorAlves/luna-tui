import Foundation

/// A conversation as the inbox names it.
struct SlackChannel: Equatable, Hashable, Sendable {
    enum Kind: String, Sendable {
        case channel, group, dm, mpim
    }

    var id: String
    /// The channel's name; for a DM, the other person's name.
    var name: String
    var kind: Kind

    var isDirect: Bool { kind == .dm || kind == .mpim }
}

/// Who wrote a message.
struct SlackAuthor: Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var isBot: Bool

    /// "MK" for Mika Kato, "GH" for GitHub: the row's tile.
    var initials: String { ChatName.initials(name) }

    /// "Mika", for "Mika is a VIP".
    var firstName: String { ChatName.first(name) }
}

/// Why a message is in the inbox, as a matched key: `me`, `dm`,
/// `broadcast:here`, `keyword:<word>`, `channel:C…`, `reaction`.
typealias SlackMatch = String

/// How an item came in.
enum SlackItemKind: String, Sendable {
    case mention, dm, watch, automated, reaction
}

/// One message of a thread, in memory only: the context before an ask, or
/// the thread pane's messages.
struct SlackMessage: Equatable, Sendable, Identifiable {
    var ts: String
    var author: SlackAuthor
    var text: String
    /// The files it carries, by name. Memory only.
    var files: [String] = []
    /// Yours, as the machine said.
    var mine = false
    /// The message with its formatting, when the machine read it. Memory only.
    var formatted: AttributedString? = nil
    var id: String { ts }
}

/// One row of the inbox: a thread, a DM conversation or a reaction, as the
/// machine folded it from every message addressed to you in it. All of it
/// lives in memory; nothing of it is kept on this Mac.
struct SlackItem: Equatable, Sendable, Identifiable {
    /// The machine's: `<team>:<channel>:<root ts>`; a DM's top-level messages are one row,
    /// ending `:dm`; a reaction's adds `:reaction`.
    var id: String
    var kind: SlackItemKind
    var channel: SlackChannel
    var author: SlackAuthor
    /// The latest folded message's text, plain. Memory only.
    var text: String
    /// Slack's ts of the latest folded message.
    var ts: String
    /// The thread's root when the message is a reply in one.
    var threadTs: String?
    /// Messages folded in.
    var count = 1
    /// Replies in the thread, as last read.
    var replies = 0
    var matched: [SlackMatch] = []
    /// Up to three messages before the latest. Memory only.
    var context: [SlackMessage] = []
    var permalink = ""
    var triage: ChatTriage? = nil
    /// The latest message in its thread is yours.
    var youReplied = false
    var arrivedAt: Date
    var doneAt: Date? = nil
    var snoozedUntil: Date? = nil
    var reopenedAt: Date? = nil
    /// The board ticket made from it.
    var linkedTicket: UUID? = nil
    /// What the machine says of it: its split and its clock are the machine's.
    var machine = SlackMachineFacts()

    /// The latest message as a date.
    var date: Date { SlackTs.date(ts) }

    /// The priority shown: the triage's; nil is unsorted.
    var priority: ChatPriority? { triage?.priority }
    var overridden: Bool { triage?.overridden ?? false }
}

/// Slack's ts (`1730112345.000100`) as a date, and a date as one.
enum SlackTs {
    static func date(_ ts: String) -> Date { Date(timeIntervalSince1970: Double(ts) ?? 0) }
    static func ts(_ date: Date) -> String { String(format: "%.6f", date.timeIntervalSince1970) }
    /// Older first.
    static func compare(_ a: String, _ b: String) -> Int {
        let x = Double(a) ?? 0, y = Double(b) ?? 0
        return x < y ? -1 : (x > y ? 1 : 0)
    }
    static func isNewer(_ a: String, than b: String) -> Bool { compare(a, b) > 0 }
}
