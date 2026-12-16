#if !APPSTORE
import Foundation
import LunaMachine
import Observation

// MARK: - MachineDomainStore
// What every domain but GitHub's is made of: the machine's values of one kind
// (`book`, the user's edits on top), whether they are being read, what stops
// them, and how old they are. A domain subclasses it and says what it reads
// (`read`) and what a message means (`heard`); on and off, a read that lands
// too late, and forgetting are done here. Off, it holds nothing and asks nothing.

@MainActor
@Observable
class MachineDomainStore<Value: Sendable>: MachineDomain {
    /// The connection as this domain sees it: live once it is read.
    private(set) var status: MachineConnection.Status = .off
    /// The machine's values, with the user's edits on top; views draw `book.visible`.
    var book = MirrorBook<Value>()
    /// Its reads are on their way.
    private(set) var isLoading = false
    /// When its reads last landed; nil before the first.
    private(set) var readAt: Date?

    @ObservationIgnored let link: MachineLink
    @ObservationIgnored let now: () -> Date
    /// The last word on a stream it is read on: what is held was right then.
    @ObservationIgnored private var asOf: Date?
    /// Bumped when it forgets: an answer asked before it is dropped.
    @ObservationIgnored private var forgotten = 0
    /// The read that is out; an older one that ends says nothing of it.
    @ObservationIgnored private var reading = 0
    /// Where `book` was when the stream was about to open: the tasks are listed before it, so that list is no newer than this,
    /// and whatever the stream says after it (a resumed stream replays what changed) is newer than the list.
    @ObservationIgnored private(set) var openedAt = 0

    init(link: MachineLink, now: @escaping () -> Date = { Date() }) {
        self.link = link
        self.now = now
    }

    // MARK: For a domain to say

    /// Its reads, each time the stream is ready: each through `ask`, kept with `book.adopt`. Throwing
    /// is tried again by the connection.
    func read(_ listed: MachineClient.TaskList?) async throws {}

    /// A message on the stream. A value's is `book.heard` / `book.gone`; a `.changed` of its area is
    /// read again. `super` is called, for how old what is held is.
    func heard(_ message: StreamMessage) { asOf = now() }

    /// The machine's ping, every 15 s. `super` is called.
    func pinged() async { asOf = now() }

    /// Off, or another machine: all of it goes. `super` is called.
    func forget() {
        forgotten += 1
        asOf = nil
        // Called at each change of the settings while it is off: nothing to say when nothing is held.
        if !book.isEmpty { book.forget() }
        if readAt != nil { readAt = nil }
        if isLoading { isLoading = false }
    }

    /// The flags, sleep or the address may have changed.
    func configurationChanged() {}

    // MARK: For a view to draw

    /// Why it isn't read, in the machine's words.
    var problem: String? { if case .down(let why) = status { why } else { nil } }

    /// How old what is drawn is while it isn't live; nil when it is live, or nothing was ever read.
    var staleAge: TimeInterval? {
        guard status != .live, readAt != nil, let asOf else { return nil }
        return max(0, now().timeIntervalSince(asOf))
    }

    // MARK: Asking

    /// Asks the machine; nil when Luna stopped or forgot meanwhile, so the answer is nobody's.
    func ask<T: Sendable>(_ ask: (MachineClient) async throws -> T) async throws -> T? {
        let asked = generation
        let answer = try await ask(link.client)
        try Task.checkCancellation()
        return still(asked) ? answer : nil
    }

    /// Shows an edit of one value, sends it and ends it whatever comes (`Mirror.send`). Nothing is queued:
    /// the machine down throws its words, and the edit is taken back. Text a 409 `stale_seq` stops is in
    /// `book[id].conflicts`; `current` reads the item it carries.
    func send(_ edit: Mirror<Value>.Edit, on id: String,
              current: (WireValue) -> Mirror<Value>.Versioned? = { _ in nil },
              _ request: (MachineClient) async throws -> Mirror<Value>.Versioned?) async throws {
        let asked = generation, client = link.client
        try await Mirror.send(edit, on: self, \MachineDomainStore<Value>.book[id],
                              current: { still(asked) ? current($0) : nil },
                              {
            let answer = try await request(client)
            return still(asked) ? answer : nil
        })
    }

    private var generation: Int { link.epoch + forgotten }
    private func still(_ asked: Int) -> Bool { asked == generation && status != .off }

    // MARK: MachineDomain

    func streamOpening() { openedAt = book.mark }

    func statusChanged(_ now: MachineConnection.Status) {
        if status != now { status = now }
    }

    func readAfterReady(_ listed: MachineClient.TaskList?) async throws {
        let asked = generation
        reading += 1
        let this = reading
        isLoading = true
        defer { if this == reading { isLoading = false } }
        try await read(listed)
        try Task.checkCancellation()
        guard still(asked) else { return }
        readAt = now()
        asOf = readAt
    }
}
#endif
