import Foundation

/// Who the machine's Slack says it is, for the sidebar's "Slack live · acme.slack.com".
struct SlackAccount: Equatable, Sendable {
    var userId: String
    var name: String
    /// "Acme", and `https://acme.slack.com/`.
    var team: String
    var url: String

    /// "acme.slack.com".
    var host: String {
        URL(string: url)?.host ?? url.replacingOccurrences(of: "https://", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
}

/// The machine's Slack rules as the rows read them (`SlackMachine.settings`): never kept on this Mac.
struct SlackSettings: Equatable, Sendable {
    /// The workspace, when there is one.
    var account: SlackAccount? = nil
    /// Minutes between two reads; one by default.
    var readEveryMinutes = 1
    /// Quiet hours; nil when there are none.
    var quietHours: ChatQuietHours? = .standard
    /// Done also moves your read cursor in Slack.
    var markRead = false
}
