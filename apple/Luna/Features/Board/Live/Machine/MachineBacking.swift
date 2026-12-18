import Foundation
import LunaMachine

/// The board kept by the Luna machine: its tickets and planner as they are
/// read and streamed, your changes shown at once and sent, what the machine
/// decides asked of it. Down, the board is what was last read and nothing
/// changes it: an action is refused with the reason, never kept for later.
@MainActor
final class MachineBacking {
    private weak var host: BoardStore?
    private let source: any MachineTicketsSource
    private let localFile: any BoardFile
    private let cacheFile: any BoardFile
    private let now: () -> Date
    /// How long typing is gathered before it goes out.
    private let pause: Duration
    /// Opens a ticket's page: a gate is answered there, never from a card.
    private let opening: @MainActor (UUID) -> Void
    /// Minutes focused, told when they can be (`MachineOutbox`).
    private let focused: @MainActor (UUID, Int, String) -> Void

    /// Something of the machine's was heard while it is there.
    var onLive: () -> Void = {}

    private var local = MachineBoardLocal()
    private var outgoing = TicketOutgoing()
    private var labelIds: [String: String] = [:]
    private let made = MachineBoardMap.Made()
    /// Each ticket's seq as the board last showed it: an edit is made over what was seen.
    private var shown: [String: Int] = [:]
    /// The changes that aren't a ticket's fields, one at a time, in the order made.
    private var queue: [MachineBoardChange] = []
    private var worker: Task<Void, Never>?
    private var typing: Task<Void, Never>?
    /// What is shown as you made it until its own changes are answered.
    private var held = Held()
    /// Tickets to start once they are made.
    private var startOnceMade: Set<UUID> = []
    /// Tickets whose making wasn't answered: shown as they are, and tried again from a click.
    private(set) var unmade: [UUID: String] = [:]
    /// The board last read, while nothing is read yet.
    private var cached: Board?
    private var save: Task<Void, Never>?
    /// How long after the board changes it is kept for the next launch.
    private let keepAfter: Duration
    /// How the wait before keeping is made; a test steps it.
    private let sleep: @Sendable (Duration) async throws -> Void
    private var keeping: Task<Void, Never>?
    /// Where the board is written, one write at a time: it is every ticket, too much for the main thread.
    private static let writing = DispatchQueue(label: "dev.higoralves.Luna.board-cache", qos: .utility)

    /// Shown as you made them, by what they are.
    private struct Held {
        var tasks: [UUID: BoardTask] = [:]
        var checklists: [UUID: [BoardCheck]] = [:]
        var comments: [UUID: [BoardComment]] = [:]
        /// The planner's lists, with how many changes of each are out.
        var kinds: [StreamEntity.Kind: Int] = [:]
        var settings: (settings: BoardSettings, out: Int)?
        var isEmpty: Bool { tasks.isEmpty && checklists.isEmpty && comments.isEmpty && kinds.isEmpty && settings == nil }
    }

    init(source: any MachineTicketsSource, local: any BoardFile = BoardDiskFile.live("board-local.json"), cache: any BoardFile = BoardDiskFile.live("board-cache.json"),
         now: @escaping () -> Date = Date.init, pause: Duration = .milliseconds(600), keepAfter: Duration = .seconds(10),
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         open: (@MainActor (UUID) -> Void)? = nil, navigator: BoardNavigator = .shared,
         focused: @escaping @MainActor (UUID, Int, String) -> Void = { _, _, _ in }) {
        self.source = source
        localFile = local
        cacheFile = cache
        self.now = now
        self.pause = pause
        self.keepAfter = keepAfter
        self.sleep = sleep
        opening = open ?? { navigator.pageTask = $0 }
        self.focused = focused
    }

    // MARK: - The store's

    var tickets: any MachineTicketsSource { source }
    /// Why nothing can be changed now; nil when it can.
    var readOnly: String? { source.refusal }

    /// A gate is answered in the ticket's page, never from a card.
    func open(_ id: UUID) { opening(id) }

    func refusal(from before: Board, to after: Board) -> String? {
        guard let why = readOnly else { return nil }
        var ids = MachineBoardChanges.Ids(labels: labelIds, focusBlocks: source.planner.keepsFocusBlocks, boardOrder: source.planner.keepsBoardOrder)
        let changes = MachineBoardChanges.between(before, after, ids: &ids).filter { change in
            switch change {
            // Already happened: told once the machine is back, or by its session's report.
            case .focus: false
            case .comment(_, let c): c.author == .you
            default: true
            }
        }
        return changes.isEmpty ? nil : why
    }

    func attach(to host: BoardStore) {
        self.host = host
        let decoder = Self.decoder
        local = localFile.read().flatMap { try? decoder.decode(MachineBoardLocal.self, from: $0) } ?? MachineBoardLocal()
        cached = cacheFile.read().flatMap { try? decoder.decode(Board.self, from: $0) }
        source.onChange = { [weak self] in
            guard let self else { return }
            refresh()
            if source.refusal == nil { onLive() }
        }
        refresh()
    }

    /// Typing that was gathered goes out now; this Mac's part and the board are kept before it returns.
    func flush() {
        typing?.cancel()
        sendTyped()
        save?.cancel()
        saveNow()
        keeping?.cancel()
        keepNow()
        Self.writing.sync {}
    }

    func changed(from before: Board?) {
        guard let before, let host else { return }
        let after = host.board
        var ids = MachineBoardChanges.Ids(labels: labelIds, focusBlocks: source.planner.keepsFocusBlocks, boardOrder: source.planner.keepsBoardOrder)
        let changes = MachineBoardChanges.between(before, after, ids: &ids)
        labelIds = ids.labels
        local.take(from: after)
        // A new ticket's own choices are this Mac's too.
        scheduleSave()
        for change in changes {
            if case .create(let task) = change { note(made: task.id, task.source) }
            take(change, board: after)
        }
        if !queue.isEmpty { work() }
        if !outgoing.isEmpty { scheduleTyped() }
        // What is refused is taken back; what is being made says so.
        let shows = changes.contains { change in
            switch change {
            case .refused, .create: true
            default: false
            }
        }
        if shows { refresh() }
    }

    /// How a ticket was made here: its text is the user's own only when they typed it (`SessionToolText.isPersons`).
    func note(made ticket: UUID, _ source: TaskSource) {
        local.made[ticket] = source
        scheduleSave()
        refresh()
    }

    // MARK: - Reading

    /// The board as the machine has it, with what is on its way on top.
    private func refresh() {
        guard let host else { return }
        guard source.readAt != nil || !source.tickets.isEmpty else {
            // Nothing read yet: what was last read, if anything was.
            var board = cached ?? Board()
            board.machine = BoardMachineState(setUp: source.isSetUp, readOnly: source.refusal, readAt: cached?.machine?.readAt, failure: source.failure)
            if cached == nil { board.collapsed = Set(local.collapsed.compactMap(BoardStage.init(rawValue:))) }
            if board != host.board { host.adopt(board) }
            return
        }
        let tickets = source.tickets
        let fresh = MachineBoardMap.labelNames(source.planner)
        // Its own names win; a label still being made keeps the id it was given.
        let making = labelIds.filter { entry in held.kinds[.label] != nil && !fresh.keys.contains(entry.value) }
        labelIds = Dictionary(fresh.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a }).merging(making) { server, _ in server }
        var board = MachineBoardMap.board(.init(
            tickets: tickets, notes: source.notes, planner: source.planner, settings: source.plannerSettings.map { .object($0.values) }, local: local,
            unsent: Dictionary(uniqueKeysWithValues: tickets.keys.compactMap { id in let unsent = outgoing.unsent(id); return unsent.isEmpty ? nil : (id, unsent) }),
            conflicts: source.conflicts, pending: source.pending, state: BoardMachineState(setUp: source.isSetUp, readOnly: source.refusal, readAt: source.readAt, failure: source.failure)), made: made)
        shown = tickets.compactMapValues(\.seq)
        overlay(&board, mine: host.board)
        if board != host.board { host.adopt(board) }
        if source.refusal == nil, board != cached {
            cached = board
            scheduleKeep()
        }
    }

    private func overlay(_ board: inout Board, mine: Board) {
        for kind in held.kinds.keys {
            switch kind {
            case .project: board.projects = mine.projects
            case .label: board.labels = mine.labels
            case .template, .recurrence: board.templates = mine.templates; board.recurrences = mine.recurrences
            case .view: board.savedViews = mine.savedViews
            case .recipe: board.harnesses = mine.harnesses
            case .day: board.settings.plannedOn = mine.settings.plannedOn; board.settings.shutDownOn = mine.settings.shutDownOn
            case .focusBlock: board.focusBlocks = mine.focusBlocks
            case .boardOrder: board.columnOrder = mine.columnOrder
            case .focus, .comment, .subtask, .unknown: break
            }
        }
        if let settings = held.settings { for field in PlannerSetting.allCases { field.read(field.value(settings.settings), into: &board.settings) } }
        guard !held.tasks.isEmpty || !held.checklists.isEmpty || !held.comments.isEmpty else { return }
        for i in board.tasks.indices {
            let id = board.tasks[i].id
            if let list = held.checklists[id] { board.tasks[i].checklist = list }
            for c in held.comments[id] ?? [] where !board.tasks[i].comments.contains(where: { $0.id == c.id }) { board.tasks[i].comments.append(c) }
        }
        for (id, task) in held.tasks where !board.tasks.contains(where: { $0.id == id }) {
            // As you have it now: it may have been typed into while it was made.
            var shown = mine.tasks.first { $0.id == id } ?? task
            shown.machine = task.machine
            shown.machine?.reason = unmade[id]
            shown.machine?.unmade = unmade[id]
            shown.machine?.isPending = unmade[id] == nil
            shown.columnId = task.columnId
            board.tasks.append(shown)
        }
    }

    // MARK: - Your changes

    private func take(_ change: MachineBoardChange, board: Board) {
        switch change {
        case .refused(let why): host?.refuse(why)
        case .edit(let id, let changes):
            // One still being made goes out with what it says then.
            guard held.tasks[id] == nil else { return }
            let ticket = MachineBoardMap.wire(id)
            guard let seq = shown[ticket] ?? source.version(of: ticket) else { host?.refuse("The Harness doesn't have this ticket."); refresh(); return }
            outgoing.edit(ticket, changes, over: seq)
        case .focus(let id, let seconds, let day): focused(id, seconds, day)
        // Offline, an agent's word is its session's report's.
        case .comment where readOnly != nil: break
        default:
            hold(change, board: board)
            queue.append(change)
        }
    }

    private func hold(_ change: MachineBoardChange, board: Board) {
        switch change {
        case .create(let task):
            var shown = task
            shown.columnId = BoardStage.intake.rawValue
            shown.machine = BoardMachineFacts(ticketId: MachineBoardMap.wire(task.id), state: "draft", words: "being made", isPending: true)
            held.tasks[task.id] = shown
        case .addSubtask(let id, _, _), .editSubtask(let id, _, _), .deleteSubtask(let id, _):
            held.checklists[id] = board.tasks.first { $0.id == id }?.checklist
        case .comment(let id, let comment): held.comments[id, default: []].append(comment)
        case .make(let kind, _, _), .change(let kind, _, _), .remove(let kind, _): held.kinds[kind, default: 0] += 1
        case .settings: held.settings = (board.settings, (held.settings?.out ?? 0) + 1)
        case .edit, .linkJira, .unlinkJira, .focus, .budget, .refused: break
        }
    }

    private func release(_ change: MachineBoardChange) {
        switch change {
        case .create(let task): if unmade[task.id] == nil { held.tasks[task.id] = nil }
        case .addSubtask(let id, _, _), .editSubtask(let id, _, _), .deleteSubtask(let id, _):
            let more = queue.contains { change in
                switch change {
                case .addSubtask(id, _, _), .editSubtask(id, _, _), .deleteSubtask(id, _): true
                default: false
                }
            }
            if !more { held.checklists[id] = nil }
        case .comment(let id, let comment):
            held.comments[id]?.removeAll { $0.id == comment.id }
            if held.comments[id]?.isEmpty == true { held.comments[id] = nil }
        case .make(let kind, _, _), .change(let kind, _, _), .remove(let kind, _):
            let left = (held.kinds[kind] ?? 1) - 1
            held.kinds[kind] = left > 0 ? left : nil
        case .settings:
            if let settings = held.settings { held.settings = settings.out > 1 ? (settings.settings, settings.out - 1) : nil }
        case .edit, .linkJira, .unlinkJira, .focus, .budget, .refused: break
        }
    }

    /// One at a time, in the order made: a label is there before the ticket that wears it.
    private func work() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, let change = self.queue.first, !Task.isCancelled {
                // What you just made may be written into in the same moment: it goes out as it then is.
                await Task.yield()
                do { try await self.run(change) } catch { self.failed(change, error) }
                guard !Task.isCancelled else { break }
                self.queue.removeFirst()
                self.release(change)
                self.refresh()
            }
            guard let self else { return }
            self.worker = nil
            self.sendTyped()
        }
    }

    private func run(_ change: MachineBoardChange) async throws {
        switch change {
        case .create(let made):
            let task = host?.board.tasks.first { $0.id == made.id } ?? held.tasks[made.id] ?? made
            try await make(task)
        case .comment(let id, let c):
            let author: TicketComment.Author = c.author == .agent ? .session : .person
            if let kept = try await source.ask({ try await $0.comment(ticket: MachineBoardMap.wire(id), commentId: MachineBoardMap.wire(c.id), body: c.body, kind: Self.kind(c.kind), author: author, name: c.name) }) { source.keep(kept) }
        case .addSubtask(let id, let check, let order):
            if let kept = try await source.ask({ try await $0.addSubtask(ticket: MachineBoardMap.wire(id), subtaskId: MachineBoardMap.wire(check.id), text: check.text, order: order) }) { source.keep(kept) }
        case .editSubtask(let id, let subtask, let changes):
            let sub = MachineBoardMap.wire(subtask)
            guard let seq = source.notes.subtasks[sub].version else { throw Refused("That step isn't there any more.") }
            if let kept = try await source.ask({ try await $0.editSubtask(ticket: MachineBoardMap.wire(id), sub, changes, seq: seq) }) { source.keep(kept) }
        case .deleteSubtask(let id, let subtask):
            let sub = MachineBoardMap.wire(subtask)
            _ = try await source.ask { try await $0.deleteSubtask(ticket: MachineBoardMap.wire(id), sub) }
            source.remove(subtask: sub)
        case .linkJira(let id, let key): try await source.act { try await $0.jiraLink(try await $0.jiraRef(key), ticket: MachineBoardMap.wire(id)) }
        case .unlinkJira(let id): try await source.act { try await $0.jiraUnlink(ticket: MachineBoardMap.wire(id)) }
        case .make(let kind, let id, let fields):
            if let item = try await source.ask({ try await $0.create(kind, id: id, fields) }) { source.keep(kind, item) }
        case .change(.day, let id, let fields): try await day(id, fields)
        case .change(let kind, let id, let changes):
            guard let seq = source.planner.version(of: kind, id) else { throw Refused("The Harness doesn't have it any more.") }
            if let item = try await source.ask({ try await $0.edit(kind, id: id, changes, seq: seq) }) { source.keep(kind, item) }
        case .remove(let kind, let id):
            _ = try await source.ask { try await $0.delete(kind, id: id) }
            source.remove(kind, id)
        case .settings(let values):
            guard let area = source.plannerSettings else { throw Refused("The planner's settings weren't read yet.") }
            if let client = values["client"], let why = ClientData.refusal(client, what: "Luna's board data") { throw Refused(why) }
            if let kept = try await source.ask({ try await $0.patch(.planner, MachineSettingsPatch(values: values), rev: area.rev) }) { source.keep(kept) }
        case .budget(let project, let limit):
            let id = MachineBoardMap.wire(project)
            guard let budgets = try await source.ask({ try await $0.budgets() }) else { return }
            let rev = budgets.first { $0.scope == .project && $0.id == id }?.rev ?? 0
            _ = try await source.ask { try await $0.setBudget(.project, id, limitUsd: limit, rev: rev) }
        case .edit, .focus, .refused: break
        }
    }

    private func make(_ task: BoardTask) async throws {
        let repo = source.planner.projects.visible[task.projectId.map(MachineBoardMap.wire) ?? ""]?.repo
        let draft = MachineBoardChanges.draft(task, repo: repo, labels: labelIds, start: startOnceMade.contains(task.id))
        guard let ticket = try await source.act({ try await $0.create(draft, key: "ticket:\(draft.id)") }) else { return }
        unmade[task.id] = nil
        startOnceMade.remove(task.id)
        for (i, check) in task.checklist.enumerated() {
            if let kept = try await source.ask({ try await $0.addSubtask(ticket: ticket.id, subtaskId: MachineBoardMap.wire(check.id), text: check.text, order: Double(i)) }) { source.keep(kept) }
        }
        for c in task.comments where c.author != .luna {
            if let kept = try await source.ask({ try await $0.comment(ticket: ticket.id, commentId: MachineBoardMap.wire(c.id), body: c.body, kind: Self.kind(c.kind)) }) { source.keep(kept) }
        }
        if let typed = task.jira.flatMap(MachineBoardChanges.typed) { try await source.act { try await $0.jiraLink(try await $0.jiraRef(typed), ticket: ticket.id) } }
        // Typed into while it was made.
        if let mine = host?.board.tasks.first(where: { $0.id == task.id }), let seq = source.version(of: ticket.id) {
            let sent = MachineBoardChanges.fields(task, labels: labelIds)
            let typed = MachineBoardChanges.fields(mine, labels: labelIds).filter { sent[$0.key] != $0.value }
            if !typed.isEmpty { outgoing.edit(ticket.id, typed, over: seq) }
        }
    }

    /// A day planned, or shut down: made the first time, changed after.
    private func day(_ id: String, _ fields: [String: WireValue]) async throws {
        let stamped = fields.mapValues { _ in WireValue.string(MachineBoardMap.iso(now())) }
        let item: WireValue?
        if let seq = source.planner.version(of: .day, id) { item = try await source.ask { try await $0.edit(.day, id: id, stamped, seq: seq) } }
        else { item = try await source.ask { try await $0.create(.day, id: id, stamped) } }
        if let item { source.keep(.day, item) }
    }

    private static func kind(_ kind: BoardComment.Kind) -> TicketComment.Kind {
        switch kind {
        case .summary: .summary
        case .note: .note
        case .question: .question
        case .answer: .answer
        case .status: .status
        }
    }

    private func failed(_ change: MachineBoardChange, _ error: any Error) {
        guard !(error is CancellationError) else { return }
        let why = Self.words(error)
        // A ticket you wrote is never dropped: it stays, said to be unmade, and Try again is yours.
        if case .create(let task) = change { unmade[task.id] = why }
        host?.refuse(why)
    }

    /// Makes a ticket that wasn't answered, from your click: the same request, so it is made once.
    func tryAgain(_ id: UUID) {
        guard unmade[id] != nil, let task = held.tasks[id] else { return }
        if let why = readOnly { host?.refuse(why); return }
        queue.append(.create(task))
        work()
    }

    /// Lets go of one that wasn't made.
    func letGo(_ id: UUID) {
        guard unmade.removeValue(forKey: id) != nil else { return }
        held.tasks[id] = nil
        startOnceMade.remove(id)
        refresh()
    }

    // MARK: - Typing

    private func scheduleTyped() {
        typing?.cancel()
        typing = Task { [weak self, pause] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            self?.sendTyped()
        }
    }

    private func sendTyped() {
        // A label just made may be one of theirs: it goes first.
        guard worker == nil else { return }
        for ticket in outgoing.ready {
            guard let request = outgoing.next(ticket) else { continue }
            Task { await send(request) }
        }
    }

    private func send(_ request: TicketOutgoing.Request) async {
        do {
            let seq = try await source.send(request)
            outgoing.taken(request.ticket, seq: seq)
        } catch {
            let typed = outgoing.refused(request.ticket)
            if let refusal = (error as? MachineError)?.refusal, case .staleSeq = refusal {
                if !typed.isEmpty { source.keep(conflict: typed, on: request.ticket) }
                host?.refuse("It was changed elsewhere meanwhile. Your text is kept.")
            } else if !(error is CancellationError) {
                // Not a conflict, and not lost: what was typed waits to be sent again.
                let text = request.changes.merging(typed) { $1 }.filter { ["title", "description", "criteria"].contains($0.key) }
                if !text.isEmpty { source.keep(conflict: text, on: request.ticket) }
                host?.refuse(Self.words(error))
            }
        }
        refresh()
        sendTyped()
    }

    // MARK: - Verbs

    private func refused(_ why: String) -> Bool {
        host?.refuse(why)
        return false
    }

    private func name(_ id: UUID) -> String {
        guard let host, let task = host.board.tasks.first(where: { $0.id == id }) else { return "this ticket" }
        return host.board.displayId(of: task) ?? "“\(task.title)”"
    }

    /// A drop of a card on a stage: the machine's `moves` say whether, and what it asks first.
    @discardableResult
    func place(_ id: UUID, _ stage: BoardStage, before: UUID?) -> Bool {
        if let why = readOnly { return refused(why) }
        let wire = MachineBoardMap.wire(id)
        guard let ticket = source.tickets[wire], let host else {
            return refused(held.tasks[id] != nil ? "The Harness is still making this ticket." : "The Harness doesn't have this ticket.")
        }
        if MachineBoardMap.stage(ticket.column) == stage { return reorder(id, stage, before: before, in: host.board) }
        switch TicketDrop.of(ticket, on: MachineBoardMap.column(stage)) {
        case .failure(let why): return refused(why.reason)
        case .success(let drop):
            ask(drop, id, stage)
            return true
        }
    }

    /// A card dropped inside its own stage: your manual order of it, kept on the machine (`board_order`), which never reads it.
    private func reorder(_ id: UUID, _ stage: BoardStage, before: UUID?, in board: Board) -> Bool {
        let ids = BoardLogic.arranged(BoardLogic.tasks(in: stage, of: board).map(\.id), moving: id, before: before,
                                      among: board.view.order == .priorityFirst ? board.tasks : nil)
        guard ids != board.columnOrder[stage.rawValue], let host else { return true }
        host.update { b in
            b.columnOrder[stage.rawValue] = ids
            for i in b.tasks.indices { if let at = ids.firstIndex(of: b.tasks[i].id), b.tasks[i].columnId == stage.rawValue { b.tasks[i].order = Double(at) } }
        }
        return true
    }

    /// Asks what a move asks first, then sends it.
    private func ask(_ drop: TicketDrop, _ id: UUID, _ stage: BoardStage) {
        let wire = MachineBoardMap.wire(id)
        func send(_ drop: TicketDrop) {
            Task { [weak self] in
                guard let self else { return }
                do { try await source.act { try await $0.move(wire, drop) } } catch {
                    if let error = error as? MachineError, let more = drop.asks(after: error) { question(more, drop) }
                    else if !(error is CancellationError) { host?.refuse(Self.words(error)) }
                }
                refresh()
            }
        }
        func question(_ ask: TicketDrop.Ask, _ drop: TicketDrop) {
            let title = "Move \(name(id)) to \(MachineBoardMap.column(stage).rawValue)?"
            switch ask {
            case .confirm(let sentence):
                host?.ask(BoardAsk(title: title, message: sentence, verb: "Move", destructive: true) { _ in send(drop.confirmed()) })
            }
        }
        if let first = drop.asks { question(first, drop) } else { send(drop) }
    }

    func delete(_ ids: [UUID]) -> Bool {
        if let why = readOnly { return refused(why) }
        for id in ids where unmade[id] != nil { letGo(id) }
        let tickets = ids.compactMap { source.tickets[MachineBoardMap.wire($0)] }
        guard !tickets.isEmpty else { return false }
        for ticket in tickets {
            if let action = ticket.action("delete"), !action.allowed { return refused("\(name(UUID(uuidString: ticket.id) ?? UUID())): \(action.reason ?? "it can't be deleted.")") }
        }
        let title = tickets.count == 1 ? "Delete \(name(ids[0]))?" : "Delete \(tickets.count) tickets?"
        host?.ask(BoardAsk(title: title, message: tickets.count == 1 ? "This deletes the ticket and its history." : "This deletes the tickets and their history.", verb: "Delete", destructive: true) { [weak self] _ in
            Task { [weak self] in
                for ticket in tickets {
                    guard let self else { return }
                    do {
                        _ = try await source.ask { try await $0.deleteTicket(ticket.id) }
                        source.remove(ticket: ticket.id)
                    } catch { if !(error is CancellationError) { host?.refuse(Self.words(error)) } }
                }
            }
        })
        return true
    }

    func start(_ id: UUID) -> Bool {
        if let why = readOnly { return refused(why) }
        if held.tasks[id] != nil { startOnceMade.insert(id); return true }
        guard let ticket = source.tickets[MachineBoardMap.wire(id)] else { return refused("The Harness doesn't have this ticket.") }
        if let action = ticket.action("start"), !action.allowed { return refused(action.reason ?? "It can't be started.") }
        Task { [weak self] in
            guard let self else { return }
            do { try await source.act { try await $0.start(ticket: ticket.id) } } catch { if !(error is CancellationError) { host?.refuse(Self.words(error)) } }
        }
        return true
    }

    private struct Refused: LocalizedError {
        let why: String
        init(_ why: String) { self.why = why }
        var errorDescription: String? { why }
    }

    static func words(_ error: any Error) -> String { (error as? MachineError)?.message ?? error.localizedDescription }

    // MARK: - This Mac's own files

    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = .sortedKeys; return e }()

    private func scheduleSave() {
        guard save == nil else { return }
        save = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    private func saveNow() {
        save = nil
        guard let data = try? Self.encoder.encode(local) else { return }
        if data != localFile.read() { localFile.write(data) }
    }

    private func scheduleKeep() {
        guard keeping == nil else { return }
        keeping = Task { [weak self, keepAfter, sleep] in
            try? await sleep(keepAfter)
            guard !Task.isCancelled else { return }
            self?.keepNow()
        }
    }

    private func keepNow() {
        keeping = nil
        guard let board = cached else { return }
        let file = cacheFile, encoder = Self.encoder
        Self.writing.async { if let data = try? encoder.encode(board) { file.write(data) } }
    }
}
