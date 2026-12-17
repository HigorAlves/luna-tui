import Foundation
import LunaCore
import LunaMachine
import BuddyEngine
import LunaDesign
import LunaMachine

// MARK: - Opening

extension InboxMachine {
    /// Who reads what now: the board's machine, Git's, Slack's.
    @MainActor static let liveReads: @MainActor () -> Reads = { reads() }

    @MainActor static func reads(store: BoardStore = .shared, slack: SlackInbox = .shared) -> Reads {
        Reads(tickets: store.board.machine != nil, github: GitStore.hasMachine, slack: slack.isSetUp)
    }
}

extension InboxMachine {
    /// The item where it is acted on, in Luna's window, and seen from then on. A ticket's gate opens its ticket.
    @MainActor
    static func open(_ item: MachineInbox.Item, inbox: InboxMachine = .shared, nav: BoardNavigator = .shared,
                     slackPane: InboxSlackPane = .shared, island: IslandState = .shared) {
        switch place(item) {
        case .ticket(let id): nav.show(task: id)
        case .pull(let url): nav.open(pullRequest: url)
        case .slack(let id):
            slackPane.pick(id)
            nav.showInbox(tab: InboxSlack.tabId)
        case .machine(let view): nav.showMachine(view)
        case .machineSettings: island.openSettings(at: .machine)
        case .nowhere: nav.showInbox(tab: Inbox.allTab)
        }
        seen(item, inbox: inbox)
    }

    /// Marked once, and silently: a refusal of it changes nothing for you.
    @MainActor
    static func seen(_ item: MachineInbox.Item, inbox: InboxMachine = .shared) {
        guard item.seenAt == nil else { return }
        Task { _ = await inbox.mark(item.key, .seen) }
    }
}
