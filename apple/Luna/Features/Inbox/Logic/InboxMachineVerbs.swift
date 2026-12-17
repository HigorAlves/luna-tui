import Foundation
import LunaMachine

/// What the window's Inbox asks before it acts on the machine's items: each
/// one prompt, answered only while what was shown still waits, and one request.
@MainActor
struct InboxMachineVerbs {
    let inbox: InboxMachine
    /// What couldn't be done, said for a moment.
    let refuse: (String) -> Void

    func target(_ item: MachineInbox.Item, _ name: String) -> InboxTarget { InboxTarget(key: item.key, name: name, rev: item.rev) }

    private func holds(_ t: InboxTarget) -> Bool { inbox.items?.contains { $0.key == t.key && $0.rev == t.rev } == true }

    func snooze(_ item: MachineInbox.Item, name: String, now: Date = Date()) -> KeyPrompt {
        let rows = InboxChat.snoozeRows(now: now)
        return KeyPrompt(target(item, name), question: "Snooze \(name)", facts: [.init(label: "Back", value: "Before then if it becomes something else")], verb: "Snooze", accepts: .yOrReturn,
                         body: .pick(.init(options: rows.map { .init(id: $0.id, title: $0.title, detail: $0.detail) })), stillValid: holds) { t, reply in
            guard case .pick(let id) = reply, let until = rows.first(where: { $0.id == id })?.until else { return }
            send(t.key, .snooze(until: until))
        }
    }

    func done(_ item: MachineInbox.Item, name: String) {
        let inbox = inbox, refuse = refuse
        Task { if let why = await inbox.done(item, name: name) { refuse(why) } }
    }

    func undo() {
        let inbox = inbox, refuse = refuse
        Task { if let why = await inbox.undoDone() { refuse(why) } }
    }

    private func send(_ key: String, _ mark: InboxMark) {
        let inbox = inbox, refuse = refuse
        Task { if let why = await inbox.mark(key, mark) { refuse(why) } }
    }

    /// Every gate one yes answers, listed, by y alone; what a release's does is said before it.
    func approveAll(_ items: [MachineInbox.Item], board: Board) -> KeyPrompt? {
        let gates = InboxMachine.together(items) { InboxMachine.name($0, board: board) ?? $0.title }
        guard !gates.isEmpty else { return nil }
        let inbox = inbox
        return KeyPrompt.approveAll(gates, question: "Approve all \(gates.count)?", facts: Self.facts(gates, items: items, board: board), as: nil, stillValid: { gate in
            inbox.items?.contains { $0.taskId == gate.ticket.id && $0.gate?.id == gate.gate && $0.split == .approve } == true
        }) { held in
            Task { await inbox.approveAll(held) }
        }
    }

    /// What is listed whole; the rest is counted.
    nonisolated static let listed = 8
    nonisolated static let release = "Approving a release merges its pull request"

    nonisolated static func facts(_ gates: [GateTarget], items: [MachineInbox.Item], board: Board) -> [KeyPrompt.Fact] {
        var out = gates.prefix(listed).map { gate in
            KeyPrompt.Fact(label: gate.name, value: items.first { $0.taskId == gate.ticket.id && $0.gate?.id == gate.gate }.map { "\($0.title) · \($0.why)" } ?? "")
        }
        if gates.count > listed { out.append(.init(label: "And", value: "\(gates.count - listed) more")) }
        let warned = gates.compactMap { gate -> KeyPrompt.Fact? in
            let item = items.first { $0.taskId == gate.ticket.id && $0.gate?.id == gate.gate }
            if let confirm = item?.action("approve")?.confirm { return .init(label: "Then \(gate.name)", value: confirm) }
            let state = board.tasks.first { $0.id == UUID(uuidString: gate.ticket.id) }?.machine?.state
            return state == "awaiting_ship" ? .init(label: "Then \(gate.name)", value: release) : nil
        }
        return out + warned
    }
}
