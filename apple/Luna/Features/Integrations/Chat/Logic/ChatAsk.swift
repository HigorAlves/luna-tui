import Foundation

/// One open item of a chat tool as another chat tool sees it: what "same
/// ask, two tools" compares, names in its band and links to one ticket.
/// Each tool makes its own (Slack's in `InboxSlackAsks`); the tool that
/// shows the band knows no other tool's types. Memory only.
struct ChatAsk: Equatable, Sendable {
    /// The tool's name, as the band says it: "Slack".
    var tool: String
    /// The tool's own id for the item.
    var id: String
    /// What a ticket standing for it says outside the board: "slack:<item>".
    var ref: String
    /// Who wrote it, by name.
    var author: String
    /// A bot's or an app's: never the ask.
    var isBot: Bool
    /// Read from the tool since launch: before that it has no words.
    var hydrated: Bool
    /// Settled by the tool's rules: no reply needed.
    var settled: Bool
    var doneAt: Date?
    /// Its latest message.
    var at: Date
    /// Its latest message, then the messages before it, one per line.
    var text: String
    /// Where it is, in the tool's words: "#incidents".
    var place: String
    /// The tool's link to it; empty when there is none.
    var link: String
    /// The board ticket it is on.
    var linkedTicket: UUID?
    var priority: ChatPriority?
}

/// Another chat tool's inbox, as the tool showing the band reaches it: its
/// open asks, one by id, linking one to a ticket, and showing one in its own
/// tab. Every call is from your click; nothing is sent to the tool.
@MainActor
protocol ChatAskSource: AnyObject {
    /// Needs a reply, Decide, Waiting on others and For your information;
    /// none while the tool isn't set up.
    var openAsks: [ChatAsk] { get }
    func ask(_ id: String) -> ChatAsk?
    /// The item now points at the ticket (nil: at none).
    func linked(_ id: String, ticket: UUID?)
    /// The Inbox opens the tool's tab with the item picked.
    func showAsk(_ id: String)
}
