#if !APPSTORE
import Foundation
import LunaMachine
import Observation

// MARK: - MachineInboxDomain
// The inbox, its digest and notices from the Luna machine (Labs: Inbox from
// the Luna machine). Reads its area, the list, the digest and the notices once
// the stream is ready, then again on `inbox.changed` and `notices.changed`;
// `InboxMachine` draws it, `InboxSay` says the notices, each once. A mark, an
// approve-all and the digest's seen go only from a click or a key.

@MainActor
@Observable
final class MachineInboxDomain: MachineDomainStore<MachineInbox.Item>, InboxMachineSource {
    private var list = InboxBook()
    private(set) var digest: MachineDigest?
    /// The area, with its rev; nil before it was read.
    private(set) var kept: MachineSettingsArea?
    private(set) var isSwitching = false

    @ObservationIgnored private let inbox: @MainActor () -> InboxMachine?
    @ObservationIgnored private let say: @MainActor ([MachineNotice]) -> [String]
    @ObservationIgnored private let ledgers: Ledgers
    @ObservationIgnored private var digestAsked: Date?
    @ObservationIgnored private var readsList = Again()
    @ObservationIgnored private var readsNotices = Again()
    @ObservationIgnored private var listAt = Date.distantPast

    /// Without its loop the machine says nothing when the list moves: an older one is read again on a ping.
    nonisolated static let staleAfter: TimeInterval = 60
    /// Pages of notices one read takes at most.
    nonisolated static let pages = 20

    /// One read at a time; what comes meanwhile is one more.
    private struct Again { var running = false, wanted = false }

    /// Where the ledgers are kept, by the machine's address; with no defaults, in memory.
    @MainActor
    final class Ledgers {
        private let defaults: UserDefaults?
        private var memory: Data?
        init(defaults: UserDefaults?) { self.defaults = defaults }

        static var live: Ledgers { Ledgers(defaults: HookServer.isTestHost ? nil : .standard) }

        private var all: [String: NoticeLedger] {
            get {
                let data = defaults.map { $0.data(forKey: Preference.machineNotices.rawValue) } ?? memory
                return data.flatMap { try? JSONDecoder().decode([String: NoticeLedger].self, from: $0) } ?? [:]
            }
            set {
                guard let data = try? JSONEncoder().encode(newValue) else { return }
                if let defaults { defaults.set(data, forKey: Preference.machineNotices.rawValue) } else { memory = data }
            }
        }

        subscript(_ place: String) -> NoticeLedger {
            get { all[place] ?? NoticeLedger() }
            set { if all[place] != newValue { all[place] = newValue } }
        }
    }

    init(link: MachineLink, now: @escaping () -> Date = { Date() },
         ledgers: Ledgers = .live,
         inbox: @escaping @MainActor () -> InboxMachine? = { HookServer.isTestHost ? nil : .shared },
         say: @escaping @MainActor ([MachineNotice]) -> [String] = { InboxSay.shared.hear($0) }) {
        self.ledgers = ledgers
        self.inbox = inbox
        self.say = say
        super.init(link: link, now: now)
    }

    // MARK: InboxMachineSource

    var items: [MachineInbox.Item] { list.shown(now()) }
    var refusal: String? {
        switch status {
        case .live: nil
        case .off: "The Inbox from the Harness is off."
        case .connecting: "Luna is reading the Harness."
        case .down(let why): why
        }
    }
    var makesNotices: Bool? { kept?.enabled }
    /// Items this build couldn't read: said, never guessed.
    var unreadable: Int { list.unreadable }

    func rev(of key: String) -> Int? { list.item(key)?.rev }

    func mark(_ key: String, _ mark: InboxMark, rev: Int?) async -> String? {
        // Once listed again, the list says its rev.
        guard let rev = list.item(key)?.rev ?? rev else { return "It isn't waiting any more." }
        guard !list.isPending(key) else { return "It is on its way." }
        list.intend(mark, on: key, now: now())
        do {
            guard let kept = try await ask({ try await $0.markInbox(key, rev: rev, mark) }) else { return nil }
            list.kept(kept)
            // Taken back, it is to be listed again.
            if list.item(key) == nil { reread() }
            return nil
        } catch {
            list.refused(key, current: (error as? MachineError)?.current())
            if error is CancellationError { return nil }
            if case .staleRev? = (error as? MachineError)?.refusal { return "It changed meanwhile: this is how it is now." }
            return MachineBacking.words(error)
        }
    }

    func approveAll(_ gates: InboxApproveAll) async throws -> [InboxApproved.Result] {
        try await ask { try await $0.approveAll(gates) }?.results ?? []
    }

    /// Up to when the digest shown was asked: what changed since stays new.
    func digestSeen() async -> String? {
        guard let at = digestAsked else { return nil }
        if let why = refusal { return why }
        do {
            _ = try await ask { try await $0.digestSeen(DigestSeen(at: MachineDate.text(at))) }
            try await readDigest()
            return nil
        } catch { return MachineBacking.words(error) }
    }

    func refresh() { reread() }

    // MARK: Reading

    override func read(_ listed: MachineClient.TaskList?) async throws {
        try await readArea()
        try await readItems()
        inbox()?.take(self)
        try? await readDigest()
        hearNotices()
    }

    private func readArea() async throws {
        guard let area = try await ask({ try await $0.settings(.inbox) }) else { return }
        take(area)
    }

    private func take(_ area: MachineSettingsArea) {
        if let kept, area.rev < kept.rev { return }
        kept = area
    }

    private func readItems() async throws {
        for _ in 0..<3 {
            let asked = list.mark
            guard let read = try await ask({ try await $0.inbox() }) else { return }
            var next = list
            guard next.adopt(read, askedAt: asked) else { continue }
            listAt = now()
            if next != list { list = next }
            return
        }
        listAt = .distantPast
    }

    private func readDigest() async throws {
        let asked = now()
        guard let read = try await ask({ try await $0.digest() }) else { return }
        digestAsked = asked
        if digest != read { digest = read }
    }

    override func heard(_ message: StreamMessage) {
        super.heard(message)
        guard case .changed(let change) = message else { return }
        switch change.area {
        case .inbox: reread()
        case .notices: hearNotices()
        case .settings where change.settingsArea == MachineSettingsArea.Name.inbox.rawValue: Task { try? await readArea() }
        default: break
        }
    }

    private func reread() {
        again(\.readsList) { me in
            do {
                try await me.readItems()
                try await me.readDigest()
            } catch { me.listAt = .distantPast }
        }
    }

    private func again(_ which: ReferenceWritableKeyPath<MachineInboxDomain, Again>, _ work: @escaping @MainActor (MachineInboxDomain) async -> Void) {
        guard !self[keyPath: which].running else { self[keyPath: which].wanted = true; return }
        self[keyPath: which].running = true
        Task {
            repeat {
                self[keyPath: which].wanted = false
                await work(self)
            } while self[keyPath: which].wanted && status == .live
            self[keyPath: which].running = false
        }
    }

    /// On, it is the machine's whether it answers or not: nothing here is worked out meanwhile.
    override func statusChanged(_ now: MachineConnection.Status) {
        super.statusChanged(now)
        if now != .off { inbox()?.take(self) }
    }

    override func pinged() async {
        await super.pinged()
        if now().timeIntervalSince(listAt) > Self.staleAfter { reread() }
    }

    override func forget() {
        super.forget()
        if list != InboxBook() { list = InboxBook() }
        if digest != nil { digest = nil }
        if kept != nil { kept = nil }
        digestAsked = nil
        listAt = .distantPast
        if let inbox = inbox(), inbox.source === self { inbox.take(nil) }
    }

    // MARK: The notices

    /// What was made since the last one heard; the list first, so that a notice's item is there to be named.
    private func hearNotices() {
        again(\.readsNotices) { me in
            guard let found = try? await me.newNotices(), !found.isEmpty else { return }
            try? await me.readItems()
            // Off, or another machine, meanwhile: nothing of it is said.
            guard me.status == .live else { return }
            let said = me.say(NoticeLedger.oneEach(found))
            guard !said.isEmpty else { return }
            // Each kept once: another Mac doesn't say it again.
            let keys = Set(found.filter { said.contains($0.id) }.map(\.itemKey))
            let ids = found.filter { keys.contains($0.itemKey) }.map(\.id)
            _ = try? await me.ask { try await $0.noticesSeen(NoticesSeen(ids: ids)) }
        }
    }

    private func newNotices() async throws -> [MachineNotice] {
        let place = self.place
        var ledger = ledgers[place], found: [MachineNotice] = []
        for _ in 0..<Self.pages {
            let cursor = ledger.cursor
            guard let page = try await ask({ try await $0.notices(after: cursor) }) else { return [] }
            found += ledger.take(page.items)
            if page.items.isEmpty || ledger.cursor == cursor {
                ledger.caughtUp()
                break
            }
            // Kept page by page: one heard is never heard again, whatever happens next.
            ledgers[place] = ledger
        }
        ledgers[place] = ledger
        return found
    }

    private var place: String { (try? link.client.endpoint.get())?.label ?? "" }

    // MARK: Its settings

    /// Whether the machine makes notices and of what; nil when it went through, else why not.
    func change(enabled: Bool? = nil, muted: [MachineNotice.Kind]? = nil) async -> String? {
        guard let area = kept, !isSwitching else { return "The Harness's Inbox settings weren't read yet." }
        isSwitching = true
        defer { isSwitching = false }
        let values: [String: WireValue]? = muted.map { ["muted": .array($0.map { .string($0.rawValue) })] }
        do {
            guard let now = try await ask({ try await $0.patch(.inbox, .init(enabled: enabled, values: values), rev: area.rev) }) else { return nil }
            take(now)
            return nil
        } catch {
            if case .staleRev? = (error as? MachineError)?.refusal {
                try? await readArea()
                return "The Harness's Inbox settings changed meanwhile. Look at them and try again."
            }
            return MachineBacking.words(error)
        }
    }

    /// The kinds no notice is made of.
    var muted: Set<MachineNotice.Kind> {
        guard case .array(let kinds)? = kept?.values["muted"] else { return [] }
        return Set(kinds.compactMap { $0.string.flatMap(MachineNotice.Kind.init(rawValue:)) })
    }
}
#endif
