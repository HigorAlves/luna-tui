#if !APPSTORE
import Foundation
import LunaMachine
import Observation

// MARK: - MachineTicketsDomain
// The board's tickets and the planner from the Luna machine (Labs: Tickets
// from the Luna machine): read whole each time the stream is ready, then kept
// by its messages. `MachineBacking` draws it as the board.

@MainActor
@Observable
final class MachineTicketsDomain: MachineDomainStore<MachineTicket>, MachineTicketsSource {
    private(set) var notes = TicketNotes()
    private(set) var planner = PlannerBook()
    private(set) var plannerSettings: MachineSettingsArea?
    /// Ids the machine said that this build can't read: said, never guessed.
    private(set) var unreadable: [String] = []
    @ObservationIgnored var onChange: (@MainActor () -> Void)?
    /// `settings/tickets` and `settings/planner` as last read.
    private(set) var kept: [MachineSettingsArea.Name: MachineSettingsArea] = [:]
    /// The zone this Mac last told the machine: its own, and only a change of it is told.
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let zone: @MainActor () -> String
    @ObservationIgnored private var tellingZone = false
    /// How long after an update is drawn the ones that follow it are gathered.
    @ObservationIgnored private let gather: Duration
    /// How the gathering waits; a test steps it.
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var gathering: Task<Void, Never>?
    @ObservationIgnored private var undrawn = false

    init(link: MachineLink, now: @escaping () -> Date = { Date() }, gather: Duration = .milliseconds(300),
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         defaults: UserDefaults? = HookServer.isTestHost ? nil : .standard, zone: @escaping @MainActor () -> String = { TimeZone.autoupdatingCurrent.identifier }) {
        self.defaults = defaults
        self.zone = zone
        self.gather = gather
        self.sleep = sleep
        super.init(link: link, now: now)
    }

    var tickets: [String: MachineTicket] { book.visible }
    var pending: Set<String> { book.ids.filter { book[$0].isPending }.reduce(into: []) { $0.insert($1) } }
    var conflicts: [String: [(id: String, changes: TicketEdit.Changes)]] {
        book.conflicts.reduce(into: [:]) { $0[$1.id, default: []].append(($1.conflict.id, $1.conflict.changes)) }
    }

    var isSetUp: Bool { status != .off }

    var refusal: String? {
        switch status {
        case .live: nil
        case .off: "No Harness is set up."
        case .connecting: "Luna is reading the Harness."
        case .down(let why): why
        }
    }

    var failure: String? { if case .down(let why) = status { why } else { nil } }

    // MARK: Reading

    override func read(_ listed: MachineClient.TaskList?) async throws {
        // A list handed over was read before the stream opened: it is as old as that, whatever was heard since.
        let ticketsAsked = listed == nil ? book.mark : openedAt, notesAsked = (notes.comments.mark, notes.subtasks.mark)
        let marks = PlannerBook.kinds.map { ($0, planner.mark(of: $0)) }
        var list = listed
        if list == nil { list = try await ask { try await $0.tasks() } }
        guard let list else { return }
        guard let comments = try await ask({ try await $0.planner(.comment) }),
              let subtasks = try await ask({ try await $0.planner(.subtask) }) else { return }
        var entities: [(StreamEntity.Kind, Int, PlannerList)] = []
        for (kind, mark) in marks {
            guard let items = try await ask({ try await $0.planner(kind) }) else { return }
            entities.append((kind, mark, items))
        }
        // A machine that says it has no such kind (an older one) keeps Luna's own copy of it; a timeout, a
        // refused token or a 5xx is a failed read, shown as one.
        var optional: [(StreamEntity.Kind, Int, PlannerList)] = []
        for kind in PlannerBook.optionalKinds {
            let mark = planner.mark(of: kind)
            do {
                guard let items = try await ask({ try await $0.planner(kind) }) else { return }
                optional.append((kind, mark, items))
            } catch let error as MachineError where error.isUnsupported {
                continue
            }
        }
        guard try await look() != nil else { return }
        await zoneMayHaveChanged()
        let whole = list.tasks.compactMap(\.ticket)
        unreadable = list.unreadable + list.tasks.filter { $0.ticket == nil }.map(\.id)
        book.adopt(whole, askedAt: ticketsAsked)
        notes.adopt(comments: comments.items.compactMap { try? $0.decoded() }, askedAt: notesAsked.0)
        notes.adopt(subtasks: subtasks.items.compactMap { try? $0.decoded() }, askedAt: notesAsked.1)
        for (kind, mark, items) in entities + optional { try planner.adopt(kind, items: items.items, askedAt: mark) }
        onChange?()
    }

    override func heard(_ message: StreamMessage) {
        super.heard(message)
        var changed = book.heard(message)
        changed = notes.heard(message) || changed
        changed = planner.heard(message) || changed
        if case .changed(let change) = message, change.area == .settings, [MachineSettingsArea.Name.tickets, .planner].map(\.rawValue).contains(change.settingsArea ?? "") {
            Task { [weak self] in try? await self?.look() }
        }
        if changed { draw() }
    }

    /// The machine's updates come in bunches and each draw rebuilds the whole board: the first of a bunch is
    /// drawn at once, what follows it closely is drawn together.
    private func draw() {
        guard gather > .zero else { onChange?(); return }
        guard gathering == nil else { undrawn = true; return }
        onChange?()
        gathering = Task { [weak self, gather, sleep] in
            try? await sleep(gather)
            guard !Task.isCancelled, let self else { return }
            gathering = nil
            guard undrawn else { return }
            undrawn = false
            draw()
        }
    }

    override func forget() {
        let held = !book.isEmpty || plannerSettings != nil
        gathering?.cancel()
        gathering = nil
        undrawn = false
        super.forget()
        notes.forget()
        planner.forget()
        plannerSettings = nil
        kept = [:]
        unreadable = []
        if held { onChange?() }
    }

    override func statusChanged(_ now: MachineConnection.Status) {
        let was = status
        super.statusChanged(now)
        if was != now { onChange?() }
    }

    // MARK: The planner's day

    /// This Mac may be in another zone than the one it told (it travelled, awake or not): the planner's day follows it.
    /// Not at a read for its own sake: another Mac's word, or the machine's own page, stands until this one moves.
    func zoneMayHaveChanged() async {
        let now = zone()
        guard problem == nil, status != .off, !tellingZone, let defaults else { return }
        // Served before this Mac told one: where it is now is what a change is from.
        guard let last = defaults.string(forKey: Preference.machineZoneTold.rawValue) else { return told(now) }
        guard last != now else { return }
        tellingZone = true
        defer { tellingZone = false }
        for attempt in 0..<2 {
            guard let planner = kept[.planner] else { return }
            do {
                guard let kept = try await ask({ try await $0.patch(.planner, MachineSettingsPatch(values: ["timeZone": .string(now)]), rev: planner.rev) }) else { return }
                take([kept])
                told(now)
                return
            } catch let error as MachineError {
                // It changed under it: read again, and told once more. What got no answer is told at the next read.
                guard attempt == 0, case .staleRev = error.refusal, (try? await look()) != nil else { return }
            } catch { return }
        }
    }

    private func told(_ zone: String) { defaults?.set(zone, forKey: Preference.machineZoneTold.rawValue) }

    /// What the machine says of both areas: the tickets' and the planner's.
    @discardableResult
    private func look() async throws -> [MachineSettingsArea]? {
        let areas = try await ask { client in
            var read: [MachineSettingsArea] = []
            for name in [MachineSettingsArea.Name.tickets, .planner] { read.append(try await client.settings(name)) }
            return read
        }
        if let areas { take(areas) }
        return areas
    }

    private func take(_ areas: [MachineSettingsArea]) {
        for area in areas {
            // One asked before a change landed says nothing of it.
            if let had = kept[area.area], area.rev < had.rev { continue }
            kept[area.area] = area
        }
        if let planner = kept[.planner], planner != plannerSettings { plannerSettings = planner; onChange?() }
    }

    // MARK: Writing

    func version(of ticket: String) -> Int? { book[ticket].version }

    func send(_ request: TicketOutgoing.Request) async throws -> Int? {
        let edit = try TicketEdit(request.changes)
        var last: Int?
        for route in TicketEdit.Route.allCases {
            let part = edit.part(route)
            guard !part.isEmpty else { continue }
            let mirror = Mirror<MachineTicket>.Edit(id: UUID().uuidString, changes: part) { ticket, changes in ticket.set(changes) }
            defer { onChange?() }
            try await send(mirror, on: request.ticket, current: Self.current) { client in
                Self.versioned(try await client.edit(request.ticket, part, of: route, seq: request.seq, session: request.session))
            }
            last = book[request.ticket].version
        }
        return last
    }

    private static func current(_ item: WireValue) -> Mirror<MachineTicket>.Versioned? { (try? item.decoded(as: MachineTicket.self)).flatMap(versioned) }
    private static func versioned(_ ticket: MachineTicket) -> Mirror<MachineTicket>.Versioned? { ticket.seq.map { .init(ticket, version: $0) } }

    func keep(conflict typed: TicketEdit.Changes, on ticket: String) {
        let id = UUID().uuidString
        book[ticket].intend(.init(id: id, changes: typed) { t, changes in t.set(changes) })
        book[ticket].conflicted(id)
        // What it was typed over is in it.
        for old in book[ticket].conflicts where old.id != id && Set(old.changes.keys).isSubset(of: typed.keys) { book[ticket].dismiss(old.id) }
        onChange?()
    }

    func resend(conflict id: String, on ticket: String) async throws {
        guard let conflict = book[ticket].conflicts.first(where: { $0.id == id }), let seq = book[ticket].version else { return }
        let edit = try TicketEdit(conflict.changes)
        defer { onChange?() }
        // Each route's part is its own edit: one that is refused again is a conflict again.
        for route in TicketEdit.Route.allCases where !edit.part(route).isEmpty {
            let part = edit.part(route)
            let whole = edit.part(route == .text ? .plan : .text).isEmpty
            let again = whole ? conflict.resending : Mirror<MachineTicket>.Edit(id: UUID().uuidString, changes: part) { t, changes in t.set(changes) }
            if !whole { book[ticket].dismiss(id) }
            onChange?()
            try await send(again, on: ticket, current: Self.current) { client in
                Self.versioned(try await client.edit(ticket, part, of: route, seq: seq))
            }
        }
    }

    func dismiss(conflict id: String, on ticket: String) {
        book[ticket].dismiss(id)
        onChange?()
    }

    @discardableResult
    func act(_ call: (MachineClient) async throws -> MachineTicket) async throws -> MachineTicket? {
        do {
            guard let ticket = try await ask(call) else { return nil }
            book.keep(ticket)
            onChange?()
            return ticket
        } catch let error as MachineError {
            // A conflict says the ticket as it is now.
            if let now: MachineTicket = error.current() { book.keep(now); onChange?() }
            throw error
        }
    }

    func keep(_ comment: TicketComment) { notes.comments.heard(comment.id, comment, version: comment.seq ?? notes.comments[comment.id].version ?? 0); onChange?() }
    func keep(_ subtask: TicketSubtask) { notes.subtasks.heard(subtask.id, subtask, version: subtask.seq ?? notes.subtasks[subtask.id].version ?? 0); onChange?() }
    func remove(subtask id: String) { notes.subtasks.gone(id, version: notes.subtasks[id].version ?? 0); onChange?() }
    func remove(ticket id: String) { book.gone(id, version: book[id].version ?? 0); onChange?() }

    func keep(_ settings: MachineSettingsArea) { take([settings]) }

    func keep(_ kind: StreamEntity.Kind, _ item: WireValue) {
        guard let id = item["id"]?.string else { return }
        planner.heard(.entityUpdated(StreamEntity(kind: kind, id: id, seq: item["seq"]?.int ?? 0, value: item)))
        onChange?()
    }

    func remove(_ kind: StreamEntity.Kind, _ id: String) {
        planner.heard(.entityDeleted(kind, id: id, seq: planner.version(of: kind, id) ?? 0))
        onChange?()
    }
}
#endif
