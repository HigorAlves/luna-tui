#if !APPSTORE
import Foundation
import LunaMachine

// MARK: - MachineDomain
// One area of Luna's the machine serves (GitHub, tickets, the inbox, Jira,
// Slack, ops). The connection opens the one stream while a machine is set up and
// hands each what it needs; a domain keeps its own state, and one that fails
// to read is tried again by itself while the stream and the others go on.

@MainActor
protocol MachineDomain: AnyObject {
    /// The tasks are about to be listed and a stream opened after them: what
    /// changes from here on is newer than that list.
    func streamOpening()
    /// Each time the stream is ready: the domain's reads. What the stream says
    /// meanwhile is heard after. Throwing means it isn't read yet. `listed` is
    /// that list, on the first read of a stream that resumed from it and that
    /// the domain heard whole; nil, it reads its own.
    func readAfterReady(_ listed: MachineClient.TaskList?) async throws
    /// A message on the stream, whoever's it is. A resumed stream says a task
    /// only when its seq moves: what changes without one (a partial approval,
    /// an SLA clock, a Jira refresh) is read, never waited for here. On one
    /// from now (the list couldn't be read) tasks may come out of seq order.
    func heard(_ message: StreamMessage)
    /// The machine's ping, every 15 s, once the domain is read and at rest.
    func pinged() async
    /// What was read goes: the domain is off, or the machine is another one.
    func forget()
    /// The flags, sleep or the address may have changed.
    func configurationChanged()
    /// The connection as this domain sees it: live once it is read.
    func statusChanged(_ status: MachineConnection.Status)
}

extension MachineDomain {
    func streamOpening() {}
    func configurationChanged() {}
    func statusChanged(_ status: MachineConnection.Status) {}
}

/// What a domain sees of the connection.
@MainActor
final class MachineLink {
    var client: MachineClient
    let isTestHost: Bool
    /// Bumped whenever the connection stops: an answer asked before it is dropped.
    var epoch = 0
    var onRetry: (any MachineDomain) -> Bool = { _ in false }

    init(client: MachineClient, isTestHost: Bool) {
        self.client = client
        self.isTestHost = isTestHost
    }

    /// Tries a domain that is down now instead of waiting: the connection, or
    /// only its reads when the stream is open. False when nothing runs.
    func retry(_ domain: any MachineDomain) -> Bool { onRetry(domain) }
}
#endif
