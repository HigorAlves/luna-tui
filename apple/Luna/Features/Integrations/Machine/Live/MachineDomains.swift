#if !APPSTORE
import Foundation

// MARK: - MachineDomains
// Every area the machine serves, on the one connection. A domain is three
// words here (its property, its making, its place in `all`) and one file of its
// own; the connection knows none by name but GitHub.

@MainActor
struct MachineDomains {
    let github: MachineGitHubDomain
    let tickets: MachineTicketsDomain
    let inbox: MachineInboxDomain
    let jira: MachineJiraDomain
    let slack: MachineSlackDomain
    let ops: MachineOpsDomain
    /// Settings' Machine group's ear on the stream.
    let settings: MachineSettingsDomain

    /// In the order they are read and told.
    var all: [any MachineDomain] { [github, tickets, inbox, jira, slack, ops, settings] }

    init(link: MachineLink, host: MachineHost) {
        github = MachineGitHubDomain(link: link, host: host)
        tickets = MachineTicketsDomain(link: link)
        inbox = MachineInboxDomain(link: link)
        jira = MachineJiraDomain(link: link)
        slack = MachineSlackDomain(link: link)
        let ops = MachineOpsDomain(link: link)
        self.ops = ops
        settings = MachineSettingsDomain()
    }
}
#endif
