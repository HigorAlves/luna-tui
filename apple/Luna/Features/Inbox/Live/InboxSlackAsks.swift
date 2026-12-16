import Foundation
import LunaCore

/// Slack's side of "same ask, two tools": its items as another tool's asks
/// (`ChatAsk`) and its inbox as their source (`ChatAskSource`), so Teams'
/// band knows no Slack type. Only what the inbox draws is read: the machine's items.
extension SlackItem {
    var chatAsk: ChatAsk {
        ChatAsk(tool: "Slack", id: id, ref: InboxSlack.ref(id), author: author.name, isBot: author.isBot, hydrated: true,
                settled: SlackItems.isSettled(self), doneAt: doneAt, at: date,
                text: ([text] + context.map(\.text)).joined(separator: "\n"), place: SlackWords.place(channel),
                link: permalink, linkedTicket: linkedTicket, priority: priority)
    }
}

extension SlackInbox: ChatAskSource {
    /// While Slack is set up: Needs a reply, Decide, Waiting on others and For your information.
    var openAsks: [ChatAsk] {
        guard isSetUp else { return [] }
        let s = sections
        return (s.needsReply + s.decide + s.waitingOnOthers + s.fyi).map(\.chatAsk)
    }

    func ask(_ id: String) -> ChatAsk? { item(id)?.chatAsk }

    func showAsk(_ id: String) {
        InboxSlackPane.shared.pick(id)
        BoardNavigator.shared.inboxTab = InboxSlack.tabId
    }
}

extension InboxChat {
    /// The other chat tool beside a tab, for its same-ask band: Slack's inbox beside Teams'.
    @MainActor static func sameAskSource(besides tab: String, slack: SlackInbox = .shared) -> (any ChatAskSource)? {
        tab == InboxSlack.tabId ? nil : slack
    }
}
