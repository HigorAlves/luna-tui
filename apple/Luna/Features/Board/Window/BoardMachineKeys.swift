import AppKit
import LunaMachine
import SwiftUI
import LunaDesign

/// The machine's board under the registry: its own keys, the ticket's in
/// focus and the views a letter opens, in place of the local board's letters.
extension BoardView {
    var verbs: TicketVerbs? { heldVerbs.of(store) }

    private func focusedTask(_ b: Board) -> BoardTask? { focused.flatMap { id in b.tasks.first { $0.id == id } } }
    private func ticket(_ task: BoardTask?) -> MachineTicket? { task.flatMap { store.tickets?.tickets[MachineBoardMap.wire($0.id)] } }
    private var marked: [MachineTicket] { selection.compactMap { store.tickets?.tickets[MachineBoardMap.wire($0)] }.sorted { $0.id < $1.id } }

    /// Every card that needs you, in the board's order.
    nonisolated static func needing(_ groups: [Group]) -> [UUID] { groups.flatMap(\.tasks).filter { $0.machine?.waitingOnYou == true && !$0.isDone }.map(\.id) }

    /// The one a step away among them, round the end; the first with none in focus.
    nonisolated static func stepped(_ ids: [UUID], from id: UUID?, _ by: Int) -> UUID? {
        guard !ids.isEmpty else { return nil }
        guard let id, let i = ids.firstIndex(of: id) else { return by > 0 ? ids.first : ids.last }
        return ids[((i + by) % ids.count + ids.count) % ids.count]
    }

    /// Where a move in the grid lands: `down` rows in its column, or `right` to the next column with a card.
    nonisolated static func moved(_ grid: [[UUID]], from id: UUID?, down: Int = 0, right: Int = 0) -> UUID? {
        guard let id, let c = grid.firstIndex(where: { $0.contains(id) }), let r = grid[c].firstIndex(of: id) else { return grid.first { !$0.isEmpty }?.first }
        guard right != 0 else { return grid[c][min(max(0, r + down), grid[c].count - 1)] }
        var next = c + right
        while grid.indices.contains(next) {
            if !grid[next].isEmpty { return grid[next][min(r, grid[next].count - 1)] }
            next += right
        }
        return id
    }

    func machineKeys(_ groups: [Group], _ b: Board) -> KeySource {
        KeySource([
            .surface(BoardKeySurface.self, facts: { boardFacts(groups, b) }, run: { runBoard($0, $1, groups, b) }),
            .surface(TicketGateKeys.self, facts: { ticketFacts(b) }, run: { action, _ in runGate(action, b) }, prompt: { gatePrompt($0, b) }),
            .surface(BoardViewKeys.self, facts: {
                viewFacts
            }, run: { action, _ in runView(action) }),
        ], commands: verbs.map { verbs in
            TicketCommands(verbs: verbs, ticket: { ticket(focusedTask(store.board)) }, detail: { nil }, store: store, onOpen: openPage, help: {}, onBoard: command).commands
        })
    }

    private var viewFacts: BoardViewKeys.Facts {
        BoardViewKeys.Facts(machine: store.board.hasMachine, slack: slackInbox.isSetUp, git: GitStore.hasMachine, digest: inboxMachine.isOn)
    }

    /// The Inbox while the machine works it out: a ticket's keys act on the row picked, in place.
    func machineInboxView(_ rows: [InboxMachine.Row], _ b: Board, _ facts: Inbox.Facts, tab: String, extras: [InboxExtraTab]) -> some View {
        InboxMachineView(board: b, rows: rows, facts: facts, tab: Binding(get: { tab }, set: { nav.inboxTab = $0 }), focused: $inboxFocus, desk: keys, verbs: verbs,
                         onOpen: { id in focused = id; selectedTask = id }, onOpenSession: onOpenSession,
                         onPrompt: { action, id in verbs.flatMap { v in v.ticket(id).flatMap { v.prompt(action, $0) } } },
                         onGate: { action, id in if let task = store.task(id), let ticket = ticket(task) { runGate(action, task, ticket) } },
                         extras: extras, views: (viewFacts, runView), store: store, runs: runs)
    }

    private func ticketFacts(_ b: Board) -> TicketKeyFacts {
        let task = focusedTask(b)
        return TicketKeyFacts.of(task, ticket: ticket(task), detail: nil, board: b, runs: runs, onBoard: true, marked: selection.count)
    }

    private func boardFacts(_ groups: [Group], _ b: Board) -> BoardKeySurface.Facts {
        BoardKeySurface.Facts(ticket: ticketFacts(b), isEmpty: groups.allSatisfy(\.tasks.isEmpty), needsYou: Self.needing(groups).count, editable: focusedTask(b)?.isDone == false)
    }

    private func runBoard(_ action: BoardKeySurface.Action, _ stroke: KeyStroke, _ groups: [Group], _ b: Board) {
        let grid = groups.map { $0.tasks.map(\.id) }
        let column = groups.first { $0.tasks.contains { $0.id == focused } }
        switch action {
        case .left: focused = Self.moved(grid, from: focused, right: -1)
        case .right: focused = Self.moved(grid, from: focused, right: 1)
        case .down: focused = Self.moved(grid, from: focused, down: 1)
        case .up: focused = Self.moved(grid, from: focused, down: -1)
        case .first: focused = column?.tasks.first?.id ?? focused
        case .last: focused = column?.tasks.last?.id ?? focused
        case .halfDown: focused = Self.moved(grid, from: focused, down: 5)
        case .halfUp: focused = Self.moved(grid, from: focused, down: -5)
        case .column: if let n = stroke.digit, groups.indices.contains(n - 1), let first = groups[n - 1].tasks.first { focused = first.id }
        case .needsNext: focused = Self.stepped(Self.needing(groups), from: focused, 1) ?? focused
        case .needsPrevious: focused = Self.stepped(Self.needing(groups), from: focused, -1) ?? focused
        case .open, .edit: if let focused { openPage(focused) }
        case .new: sheet = NewTaskDraft(project: filter.project)
        case .issue: if let url = ticket(focusedTask(b)).flatMap(TicketKeyFacts.issue) { NSWorkspace.shared.open(url) }
        case .today: if let focused { store.schedule(focused, on: store.today) }
        case .find: nav.focusSearch()
        case .onlyMine: if filter.runs.contains(.waiting) { filter.runs.remove(.waiting) } else { filter.runs.insert(.waiting) }
        case .onlyRepo: if let p = focusedTask(b)?.projectId { filter.projects = filter.projects == [p] ? [] : [p] }
        case .byStage: group(.status, b)
        case .byRepo: group(.project, b)
        case .byAge:
            var view = b.view
            view.order = .created
            store.setView(view)
        case .byToday: nav.today = true
        case .fold: fold(column, true)
        case .unfold: fold(column, false)
        case .foldOthers: for g in groups where g.id != column?.id { fold(g, true) }
        case .mark: if let focused { if selection.remove(focused) == nil { selection.insert(focused) } }
        case .markColumn: if let column { selection.formUnion(column.tasks.map(\.id)) }
        case .clear:
            // The marks first, then the filter, then the card.
            if !selection.isEmpty { selection = [] }
            else if filter.activeCount > 0 || !filter.query.isEmpty { filter = filter.cleared; filter.query = "" }
            else { selectedTask = nil; focused = nil; quickAdd = nil }
        }
    }

    private func group(_ by: BoardViewOptions.GroupBy, _ b: Board) {
        var view = b.view
        view.groupBy = by
        store.setView(view)
    }

    private func fold(_ g: Group?, _ on: Bool) { if let stage = g?.stage { store.setCollapsed(stage, on) } }

    private func runGate(_ action: TicketGateKeys.Action, _ b: Board) {
        guard let verbs else { return }
        if marked.count > 1, let prompt = verbs.prompt(action, marked: marked) { keys.ask(prompt); return }
        guard let task = focusedTask(b), let ticket = ticket(task) else { return }
        runGate(action, task, ticket)
    }

    /// One ticket's, whatever is marked on the board: the Inbox's too.
    private func runGate(_ action: TicketGateKeys.Action, _ task: BoardTask, _ ticket: MachineTicket) {
        guard let verbs else { return }
        switch action {
        case .openGate, .openExcuse, .answer: openPage(task.id)
        case .pull: openPR(task)
        case .run: if runs.liveSession(for: task) != nil { openSession(task) } else { openPage(task.id) }
        case .startHere: runs.startHere(task.id)
        default: verbs.run(action, ticket)
        }
    }

    private func gatePrompt(_ action: TicketGateKeys.Action, _ b: Board) -> KeyPrompt? {
        if marked.count > 1, let prompt = verbs?.prompt(action, marked: marked) { return prompt }
        return ticket(focusedTask(b)).flatMap { verbs?.prompt(action, $0) }
    }

    private func runView(_ action: BoardViewKeys.Action) {
        switch action {
        case .floor: nav.showMachine(.floor)
        case .backlog: nav.showMachine(.backlog)
        case .economy: nav.showMachine(.economy)
        case .tickets: nav.showMachine(.tickets)
        case .compliance: nav.showMachine(.compliance)
        case .inbox: nav.showInbox()
        case .digest: nav.showDigest()
        case .pulls: nav.showGit()
        case .slack: nav.showInbox(tab: InboxSlack.tabId)
        }
    }

    /// The `:` commands that are the board's.
    private func command(_ command: PaletteCommand) -> PaletteProblem? {
        switch command {
        case .new(let title):
            sheet = NewTaskDraft(title: title ?? "", project: filter.project)
            return nil
        case .filter(let text): filter.query = text; return nil
        case .group(let order):
            switch order {
            case .stage: group(.status, store.board)
            case .repo: group(.project, store.board)
            case .age:
                var view = store.board.view
                view.order = .created
                store.setView(view)
            }
            return nil
        default: return PaletteProblem("Not on the board")
        }
    }
}

/// The board's verbs, kept while it shows: a prompt they asked is answered later, and they are to be there still.
@MainActor
final class BoardVerbsHeld {
    private var verbs: TicketVerbs?

    func of(_ store: BoardStore) -> TicketVerbs? {
        guard let source = store.tickets else { verbs = nil; return nil }
        if let verbs, verbs.source === source { return verbs }
        verbs = TicketVerbs.live(source: source, store: store)
        return verbs
    }
}

/// The keys of the board shown: the machine's from the registry, under its
/// footer; your own board's as they always were (`BoardKeys`).
struct BoardKeyed: ViewModifier {
    let onMachine: Bool
    let desk: KeyDesk
    let source: () -> KeySource

    func body(content: Content) -> some View {
        if onMachine {
            VStack(spacing: 0) {
                content
                TicketFooter(desk: desk)
            }
            .surfaceKeys(desk, source())
        } else {
            content
        }
    }
}

/// What the store refused, for a moment, and the question it asks: the board's
/// prompt, on its own surface or, where it has none, on one that is there as long.
struct BoardAnswers: ViewModifier {
    @Bindable var store: BoardStore
    /// The surface in front; nil where there is none.
    var desk: KeyDesk?
    var isOn = true
    /// The question is gone: what had the keys takes them again.
    var onAnswered: () -> Void = {}
    @State private var own = KeyDesk()
    @State private var shows = false
    nonisolated static let seconds: TimeInterval = 8

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if isOn, let refusal = store.refusal {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11)).foregroundStyle(InspectorInk.approval).accessibilityHidden(true)
                        Text(refusal.why).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                        Button { store.clearRefusal() } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Close")
                    }
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .frame(maxWidth: 560)
                    .background(WindowChrome.raised, in: .rect(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
                    .padding(.bottom, 44)
                    .accessibilityElement(children: .combine)
                    .task(id: refusal.id) {
                        do { try await Task.sleep(for: .seconds(Self.seconds)); store.clearRefusal() } catch {}
                    }
                }
            }
            .onChange(of: store.asking?.id, initial: true) { _, _ in if isOn, let desk { TicketAsking.show(store, on: desk) } }
            // Where no surface is (Today, the Inbox, a ritual), one only while the question is up.
            .background { if shows { Color.clear.frame(width: 0, height: 0).surfaceKeys(own, KeySource()).accessibilityHidden(true) } }
            .onChange(of: store.asking?.id, initial: true) { _, _ in
                guard isOn, desk == nil, store.asking != nil else { return }
                shows = true
                TicketAsking.show(store, on: own)
            }
            .onChange(of: own.prompt == nil) { _, closed in
                guard closed, shows else { return }
                shows = false
                onAnswered()
            }
    }
}

/// The machine away: why, what is shown meanwhile, and Try again.
struct BoardOfflineCard: View {
    let why: String
    var readAt: Date?
    var now: Date = Date()
    var retry: (() -> Void)?

    nonisolated static func line(readAt: Date?, now: Date) -> String {
        readAt.map { "The board shows what was read \(BoardLogic.ago($0, now: now)). Nothing can be changed until the Harness is back." } ?? "Nothing was read yet."
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 12.5)).foregroundStyle(InspectorInk.approval).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(why).font(.system(size: 12.5, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                Text(Self.line(readAt: readAt, now: now)).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let retry { Button("Try again", action: retry).buttonStyle(InspectorButtonStyle(tone: .grey, height: 24)) }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(InspectorInk.approval.opacity(0.1), in: .rect(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, 16).padding(.top, 12)
    }

    #if APPSTORE
    static let reconnect: (() -> Void)? = nil
    #else
    @MainActor static let reconnect: (() -> Void)? = { MachineConnection.shared.reconnect() }
    #endif
}

/// A machine's ticket, as its page or beside the board: its workspace is this view's, one per ticket.
struct TicketHost: View {
    let task: BoardTask
    var order: [UUID] = []
    var compact = false
    let onOpenSession: (UUID) -> Void
    let onBack: () -> Void
    var onOpen: (UUID) -> Void = { _ in }
    var onOpenPage: (() -> Void)?
    @State private var workspace: TicketWorkspace

    init(task: BoardTask, source: any MachineTicketsSource, order: [UUID] = [], compact: Bool = false, onOpenSession: @escaping (UUID) -> Void, onBack: @escaping () -> Void,
         onOpen: @escaping (UUID) -> Void = { _ in }, onOpenPage: (() -> Void)? = nil) {
        self.task = task
        self.order = order
        self.compact = compact
        self.onOpenSession = onOpenSession
        self.onBack = onBack
        self.onOpen = onOpen
        self.onOpenPage = onOpenPage
        _workspace = State(initialValue: TicketWorkspace(id: task.id, source: source, verbs: TicketVerbs.live(source: source)))
    }

    var body: some View {
        TicketPage(workspace: workspace, task: task, order: order, onOpenSession: onOpenSession, onBack: onBack, onOpen: onOpen, compact: compact, onOpenPage: onOpenPage)
    }
}
