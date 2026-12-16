#if !APPSTORE
import Foundation
import LunaMachine
import Observation

// MARK: - MachineSlackDomain
// Slack from the Luna machine, several workspaces. Reads the area's settings
// and its items once the stream is ready, then again on `slack.changed`;
// `SlackInbox` draws them. Luna reads no Slack itself. No text of a message
// is ever logged.

@MainActor
@Observable
final class MachineSlackDomain: MachineDomainStore<MachineSlackItem>, SlackMachineActions {
    /// What the machine holds of Slack, each workspace as it was last read.
    private(set) var snapshot: MachineSlackSnapshot?
    /// The area, with its rev; nil before it was read.
    private(set) var kept: MachineSettingsArea?
    private(set) var values: MachineSlackValues?

    @ObservationIgnored private let inbox: @MainActor () -> SlackInbox?
    /// Bumped as a write's answer lands: a list asked before it is older than it.
    @ObservationIgnored private var writes = 0
    @ObservationIgnored private var rereading = false
    @ObservationIgnored private var again = false
    @ObservationIgnored private var itemsAt = Date.distantPast

    /// The machine says only what changes: an older list is read again on a ping.
    nonisolated static let staleAfter: TimeInterval = 120

    init(link: MachineLink, now: @escaping () -> Date = { Date() },
         inbox: @escaping @MainActor () -> SlackInbox? = { SlackInbox.shared }) {
        self.inbox = inbox
        super.init(link: link, now: now)
    }

    // MARK: Reading

    override func read(_ listed: MachineClient.TaskList?) async throws {
        try await readArea()
        try await readItems()
    }

    private func readArea() async throws {
        guard let area = try await ask({ try await $0.settings(.slack) }) else { return }
        take(area)
    }

    private func take(_ area: MachineSettingsArea) {
        // One asked before a change landed says nothing of it.
        if let kept, area.rev < kept.rev { return }
        kept = area
        values = try? WireValue.object(area.values).decoded(as: MachineSlackValues.self)
        show()
    }

    /// The items; a list asked before a write landed is asked again.
    private func readItems() async throws {
        for _ in 0..<3 {
            let before = writes
            guard let read = try await ask({ try await $0.slackItems() }) else { return }
            guard before == writes else { continue }
            take(read)
            return
        }
        again = true
    }

    private func take(_ read: MachineSlackSnapshot) {
        itemsAt = now()
        if snapshot != read { snapshot = read }
        show()
    }

    /// With no machine set up it draws nothing and nothing is asked of it.
    private func show() { inbox()?.take(status == .off ? nil : self) }

    override func heard(_ message: StreamMessage) {
        super.heard(message)
        guard case .changed(let change) = message else { return }
        switch change.area {
        case .slack: reread()
        case .settings where change.settingsArea == MachineSettingsArea.Name.slack.rawValue: Task { try? await readArea() }
        case .credentials where MachineCredentials.slack.isRead: Task { await MachineCredentials.slack.load() }
        default: break
        }
    }

    /// One read at a time; what changes meanwhile is one more.
    private func reread() {
        guard !rereading else { again = true; return }
        rereading = true
        Task {
            repeat {
                again = false
                do { try await readItems() } catch { itemsAt = .distantPast }
            } while again && status == .live
            rereading = false
        }
    }

    override func pinged() async {
        await super.pinged()
        inbox()?.tick()
        if now().timeIntervalSince(itemsAt) > Self.staleAfter { reread() }
    }

    override func statusChanged(_ now: MachineConnection.Status) {
        super.statusChanged(now)
        show()
    }

    override func forget() {
        super.forget()
        if snapshot != nil { snapshot = nil }
        if kept != nil { kept = nil; values = nil }
        itemsAt = .distantPast
        let desk = MachineCredentials.slack
        if desk.isRead { desk.forget() }
        inbox()?.take(nil)
    }

    /// A change of its values alone; nil when it went through, else why not.
    func change(_ values: [String: WireValue]) async -> String? {
        guard let area = kept else { return "The Harness's Slack settings weren't read yet." }
        do {
            guard let now = try await ask({ try await $0.patch(.slack, .init(values: values), rev: area.rev) }) else { return nil }
            take(now)
            return nil
        } catch {
            if case .staleRev? = (error as? MachineError)?.refusal { try? await readArea() }
            return Self.words(error)
        }
    }

    nonisolated static func words(_ error: any Error) -> String {
        if case .staleRev? = (error as? MachineError)?.refusal { return "The Harness's Slack settings changed meanwhile. Look at them and try again." }
        return (error as? MachineError)?.message ?? error.localizedDescription
    }

    // MARK: What the user does

    func refresh() async throws {
        if let read = try await ask({ try await $0.refreshSlack() }) { take(read) }
    }

    func thread(_ id: String) async throws -> MachineSlackThread {
        guard let thread = try await ask({ try await $0.slackThread(id) }) else { throw CancellationError() }
        return thread
    }

    func reply(_ id: String, text: String, nudge: Bool, draft: (id: String, hash: String)?, key: String) async throws {
        try await write { try await $0.slackReply(id, text: text, nudge: nudge, draft: draft, key: key) }
    }
    func setDone(_ id: String, _ done: Bool) async throws { try await write { try await $0.slackDone(id, done) } }
    func undo(_ id: String) async throws { try await write { try await $0.slackUndo(id) } }
    func snooze(_ id: String, until: Date?) async throws { try await write { try await $0.slackSnooze(id, until: until) } }
    func setPriority(_ id: String, _ priority: MachineSlackPriority) async throws { try await write { try await $0.slackPriority(id, priority) } }

    func setKind(_ id: String, _ kind: String) async throws { try await write { try await $0.slackKind(id, kind) } }
    func relate(_ id: String, _ relation: MachineSlackItem.Relation.Kind, target: String?) async throws {
        try await write { try await $0.slackRelation(id, relation, target: target) }
    }

    func makeTicket(_ id: String, title: String, key: String) async throws -> String {
        guard let made = try await ask({ try await $0.slackTask(id, title: title, key: key) }) else { throw CancellationError() }
        // The item says it is one now; the board hears of the ticket by the stream.
        writes += 1
        reread()
        return made
    }

    // MARK: Watches

    func addWatch(workspace: String, kind: MachineSlackWatch.Kind, value: String, label: String, floor: MachineSlackPriority?, key: String) async throws {
        try await watch { try await $0.addSlackWatch(workspace: workspace, kind: kind, value: value, label: label, priority: floor, key: key) }
    }
    func changeWatch(_ id: String, enabled: Bool?, floor: MachineSlackPriority??) async throws {
        try await watch { try await $0.patchSlackWatch(id, enabled: enabled, floor: floor) }
    }
    func removeWatch(_ id: String) async throws {
        guard try await ask({ try await $0.deleteSlackWatch(id) }) != nil else { throw CancellationError() }
        writes += 1
        snapshot?.watches.removeAll { $0.id == id }
        show()
    }
    func usergroups(_ workspace: String) async throws -> [MachineSlackUsergroup] { try await ask { try await $0.slackUsergroups(workspace: workspace) } ?? [] }
    func channels(_ workspace: String) async throws -> [MachineSlackChannel] { try await ask { try await $0.slackChannels(workspace: workspace) } ?? [] }

    private func watch(_ request: (MachineClient) async throws -> MachineSlackWatch) async throws {
        guard let watch = try await ask(request) else { throw CancellationError() }
        writes += 1
        guard var now = snapshot else { return }
        if let i = now.watches.firstIndex(where: { $0.id == watch.id }) { now.watches[i] = watch } else { now.watches.append(watch) }
        snapshot = now
        show()
    }

    /// A write's answer is the item as it is now. The machine down says so; nothing is queued.
    private func write(_ request: (MachineClient) async throws -> MachineSlackItem) async throws {
        guard let item = try await ask(request) else { throw CancellationError() }
        writes += 1
        guard var now = snapshot else { return }
        if let i = now.items.firstIndex(where: { $0.id == item.id }) { now.items[i] = item } else { now.items.append(item) }
        snapshot = now
        show()
    }
}
#endif
