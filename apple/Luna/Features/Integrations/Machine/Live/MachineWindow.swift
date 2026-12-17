#if !APPSTORE
import AppKit
import Foundation
import LunaMachine
import Observation

// MARK: - MachineWindow
// What the window's Machine mode has open: the view, what is picked in each,
// what is typed in the search, its sheet. And what its keys do: a key, its
// button, its row in the x menu and its `:` command end in one function here
// (`source`). What is read and sent is the domain's.

/// What a prompt of Machine mode was opened on: the item, and the stamp that says it is still the one read.
struct MachineItemTarget: KeyTarget {
    let id: String
    let name: String
    var stamp = ""
    static let many = "items"
}

@MainActor
@Observable
final class MachineWindow {
    static let shared = MachineWindow(ops: MachineConnection.shared.domains.ops, running: { MachineConnection.shared.domains.tickets.tickets.values.filter(\.running) })

    enum Sheet: Identifiable, Equatable {
        case editTicket(OpsTicket, OpsTicket.Draft)
        case editCompliance(ComplianceDraft)
        case check
        case propose(OpsRepo)
        case job(MachineJobForm)
        case log(task: String, title: String)

        var id: String {
            switch self {
            case .editTicket(let t, let d): "ticket:\(t.key):\(d.id)"
            case .editCompliance(let d): "compliance:\(d.id)"
            case .check: "check"
            case .propose(let r): "propose:\(r.raw)"
            case .job(let form): "job:\(form.kind.rawValue)"
            case .log(let task, _): "log:\(task)"
            }
        }
    }

    let ops: MachineOpsDomain
    let desk = KeyDesk()
    var view: MachineView = .floor {
        didSet {
            guard view != oldValue else { return }
            query = ""
            said = nil
            opened(view)
        }
    }
    /// What is typed in the sidebar's search.
    var query = ""
    /// Which repositories the Repos cards show.
    var repoFilter: RepoFilter = .all
    /// Which drafts Compliance shows.
    var complianceFilter: ComplianceFilter = .all
    /// Bumped by `/`: the search takes the cursor.
    private(set) var searchAsks = 0
    var sheet: Sheet?
    /// What the last act did, or why it didn't, at the foot.
    var said: String?
    /// The Ticket Machine's draft picked in the inspector; nil is the first that waits.
    var pickedDraft: String?
    /// Bumped by J and K: the text scrolls that many lines.
    private(set) var scrolled = 0
    private var picked: [MachineView: String] = [:]
    /// Let go with esc: the first row isn't taken up by itself.
    private var letGo: Set<MachineView> = []
    @ObservationIgnored private let nav: BoardNavigator
    @ObservationIgnored let now: () -> Date
    /// The tickets a stage runs on now, as the board's stream keeps them.
    @ObservationIgnored private let running: @MainActor () -> [MachineTicket]
    private var isUp = false

    init(ops: MachineOpsDomain, nav: BoardNavigator = .shared, now: @escaping () -> Date = { Date() }, running: @escaping @MainActor () -> [MachineTicket] = { [] }) {
        self.ops = ops
        self.nav = nav
        self.now = now
        self.running = running
    }

    // MARK: Opening

    func appear() {
        isUp = true
        if let asked = nav.takeMachineView() { view = asked }
        opened(view)
    }

    /// Asked for while it is up.
    func asked() {
        if let asked = nav.takeMachineView() { view = asked }
    }

    func disappear() {
        isUp = false
        ops.show(nil)
    }

    private func opened(_ view: MachineView) {
        guard isUp else { return }
        ops.show(view)
    }

    // MARK: Lists

    var repos: [OpsRepo] { (ops.repos.value ?? []).map(\.repo).sorted() }
    var floorRepos: [OpsFloorRepo] { OpsFloorRepo.rows(ops.floor.value?.repos ?? [], ops.repos.value ?? []) }
    var backlogSections: [OpsSection<BacklogItem>] { BacklogItem.sections(ops.backlog.value ?? [], matching: query) }
    var ticketSections: [OpsSection<OpsTicket>] { OpsTicket.sections(ops.tickets.value ?? [], matching: query) }
    var complianceSections: [OpsSection<ComplianceDraft>] { ComplianceDraft.sections((ops.drafts.value ?? []).filter { complianceFilter.matches($0) }, matching: query) }
    var economyRows: [Economy.Row] {
        (ops.economy.value?.rows ?? []).filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.tag.localizedCaseInsensitiveContains(query) }
    }
    /// How many tickets a stage runs on now, whatever the search says.
    var runningCount: Int { running().count }
    var runningRows: [RunningBoard.Row] { RunningBoard.ordered(running().map(RunningBoard.row), matching: query) }
    var repoRows: [RepoHealth] {
        RepoBoard.ordered((ops.repos.value ?? []).filter { query.isEmpty || $0.repo.label.localizedCaseInsensitiveContains(query) }, filter: repoFilter)
    }

    /// The rows the keys walk, in their order on screen.
    var rows: [String] {
        switch view {
        case .floor: []
        case .running: runningRows.map(\.id)
        case .backlog: backlogSections.flatMap(\.items).map(\.id)
        case .tickets: ticketSections.flatMap(\.items).map(\.id)
        case .compliance: complianceSections.flatMap(\.items).map(\.id)
        case .economy: economyRows.map(\.id)
        case .repos: repoRows.map(\.id)
        case .design: ops.reports.map(\.id)
        }
    }

    /// The row picked; the first one until something is, but on the Floor.
    var pick: String? {
        let rows = rows
        if let id = picked[view], rows.contains(id) { return id }
        return view == .floor || letGo.contains(view) ? nil : rows.first
    }

    func pick(_ id: String?) {
        if id != picked[view] { pickedDraft = nil }
        picked[view] = id
        if id == nil { letGo.insert(view) } else { letGo.remove(view) }
        said = nil
    }

    var runningPick: RunningBoard.Row? { view == .running ? runningRows.first { $0.id == pick } : nil }
    var item: BacklogItem? { view == .backlog ? ops.backlog.value?.first { $0.id == pick } : nil }
    var ticket: OpsTicket? { view == .tickets ? ops.tickets.value?.first { $0.key == pick } : nil }
    var draft: ComplianceDraft? { view == .compliance ? ops.drafts.value?.first { $0.id == pick } : nil }
    var row: Economy.Row? { view == .economy ? economyRows.first { $0.id == pick } : nil }
    var repo: RepoHealth? { view == .repos ? ops.repos.value?.first { $0.id == pick } : nil }
    var report: MachineOpsDomain.Report? { view == .design ? ops.reports.first { $0.id == pick } : nil }
    /// The ticket's draft a key acts on.
    var ticketDraft: OpsTicket.Draft? {
        let waiting = ticket?.waiting ?? []
        return waiting.first { $0.id == pickedDraft } ?? waiting.first
    }

    /// The Floor's repository: nil is every one.
    var floorPick: OpsFloorRepo? {
        switch ops.floorRepo {
        case .every: nil
        case .none: floorRepos.first { $0.repo == nil }
        case .one(let repo): floorRepos.first { $0.repo == repo } ?? OpsFloorRepo.rows([], ops.repos.value ?? []).first { $0.repo == repo }
        }
    }

    func focusFloor(_ id: String?) {
        guard let id else { return ops.focusFloor(.every) }
        ops.focusFloor(id.isEmpty ? .none : .one(OpsRepo(id)))
    }

    private func walk(_ by: Int) {
        let rows = rows
        guard !rows.isEmpty else { return }
        guard let at = pick.flatMap(rows.firstIndex(of:)) else { return pick(by > 0 ? rows[0] : rows[rows.count - 1]) }
        pick(rows[max(0, min(rows.count - 1, at + by))])
    }

    // MARK: Facts

    private func hold(_ id: String?) -> MachineStop {
        MachineStop(reason: ops.offline ?? (id.map(ops.busy.contains) == true ? "the Harness is still answering" : nil))
    }

    var backlogFacts: BacklogKeys.Facts { .init(picked: item != nil, hold: hold(item?.id), waitsFor: item?.waitsFor, offline: ops.offline) }
    var ticketFacts: MachineTicketKeys.Facts {
        let draft = ticketDraft
        return .init(picked: ticket != nil, hold: hold(ticket?.key), draftOff: draft == nil ? "no draft waiting on it" : nil,
                     editOff: draft.flatMap { ticket?.canEdit($0) }, splits: draft.map { $0.isSplit && !$0.children.isEmpty } ?? false,
                     carded: ticket?.cardId != nil, offline: ops.offline)
    }
    var complianceFacts: ComplianceKeys.Facts { .init(picked: draft != nil, hold: hold(draft?.id), waiting: draft?.isWaiting ?? false, repoOff: draft?.repoOff, offline: ops.offline) }
    var economyFacts: EconomyKeys.Facts {
        .init(picked: row != nil, hold: hold(row?.id), dropOff: row?.dropOff, approveOff: row?.approveOff, restoreOff: row?.restoreOff,
              importOff: ops.economyRepo == nil ? "no repository picked" : ops.jobs.contains { $0.kind == .economyImport && !$0.isOver } ? "an import is running" : nil,
              offline: ops.offline)
    }
    var floorFacts: FloorKeys.Facts {
        .init(repos: floorRepos.count, focused: floorPick?.repo != nil, waits: floorPick?.health?.pending != nil, hold: hold(floorPick?.id), offline: ops.offline)
    }
    var repoFacts: RepoKeys.Facts { .init(picked: repo != nil, hold: hold(repo?.id), proving: repo.map { ops.proofs[$0.id]?.isRunning == true } ?? false, offline: ops.offline) }
    var designFacts: DesignReportKeys.Facts { .init(picked: report != nil, hold: hold(report?.id)) }
    var listFacts: MachineListKeys.Facts {
        .init(rows: rows.count, finds: view.find != nil, opens: view == .running && pick != nil ? "its log" : nil,
              clears: view == .floor ? floorPick != nil : pick != nil)
    }

    // MARK: Keys

    /// The keys of the view that shows, then every view's.
    var source: KeySource {
        let own: KeySource.Part = switch view {
        case .floor: .surface(FloorKeys.self, facts: { self.floorFacts }, run: { a, _ in self.run(a) }, prompt: { _ in self.basePrompt })
        case .running: .surface(RunningKeys.self, facts: { .init(picked: self.runningPick != nil) }, run: { a, _ in self.run(a) })
        case .backlog: .surface(BacklogKeys.self, facts: { self.backlogFacts }, run: { a, _ in self.run(a) }, prompt: { _ in self.declinePrompt })
        case .tickets: .surface(MachineTicketKeys.self, facts: { self.ticketFacts }, run: { a, _ in self.run(a) }, prompt: { _ in self.ticketPrompt })
        case .compliance: .surface(ComplianceKeys.self, facts: { self.complianceFacts }, run: { a, _ in self.run(a) }, prompt: { $0 == .repo ? self.repoPrompt() : self.compliancePrompt })
        case .economy: .surface(EconomyKeys.self, facts: { self.economyFacts }, run: { a, _ in self.run(a) }, prompt: { $0 == .drop ? self.dropPrompt : self.maskPrompt })
        case .repos: .surface(RepoKeys.self, facts: { self.repoFacts }, run: { a, _ in self.run(a) }, prompt: { _ in self.repo.map { self.setUpPrompt($0.repo) } })
        case .design: .surface(DesignReportKeys.self, facts: { self.designFacts }, run: { _, _ in }, prompt: { _ in self.cardPrompt })
        }
        return KeySource([own, .surface(MachineListKeys.self, facts: { self.listFacts }, run: { a, _ in self.run(a) })],
                         commands: .init(run: { self.command($0) }, ask: { self.ask($0) }))
    }

    func run(_ action: MachineListKeys.Action) {
        switch action {
        case .down: walk(1)
        case .up: walk(-1)
        case .first: pick(rows.first)
        case .last: pick(rows.last)
        case .halfDown: walk(10)
        case .halfUp: walk(-10)
        case .before: view = view.step(-1)
        case .after: view = view.step(1)
        case .find: searchAsks += 1
        case .open: if let row = runningPick { openLog(task: row.id, title: row.title) }
        case .clear: if view == .floor { focusFloor(nil) } else { pick(nil) }
        case .floor: view = .floor
        case .running: view = .running
        case .backlog: view = .backlog
        case .tickets: view = .tickets
        case .economy: view = .economy
        case .compliance: view = .compliance
        }
    }

    func run(_ action: RunningKeys.Action) {
        switch action {
        case .log: if let row = runningPick { openLog(task: row.id, title: row.title) }
        }
    }

    func run(_ action: FloorKeys.Action) {
        switch action {
        case .next: focusFloor(OpsFloorRepo.step(floorRepos, from: floorPick?.id, by: 1))
        case .previous: focusFloor(OpsFloorRepo.step(floorRepos, from: floorPick?.id, by: -1))
        case .refresh: ops.refresh(view: .floor)
        case .approveBase: break
        }
    }

    func run(_ action: BacklogKeys.Action) {
        guard action != .refresh else { return ops.refresh(view: .backlog) }
        guard let item else { return }
        switch action {
        case .promote: act(item.id, .backlog, "“\(item.title)” is a ticket now") { try await $0.backlog(.promote, item.id) }
        case .bump: act(item.id, .backlog, "One more report of “\(item.title)”") { try await $0.backlog(.bump, item.id) }
        case .decline, .refresh: break
        }
    }

    func run(_ action: MachineTicketKeys.Action) {
        guard action != .refresh else { return ops.refresh(view: .tickets) }
        guard let ticket else { return }
        switch action {
        case .edit: if let draft = ticketDraft { sheet = .editTicket(ticket, draft) }
        case .ignore:
            guard let draft = ticketDraft else { return }
            act(ticket.key, .tickets, "Ignored: kept, not posted") { try await $0.ignoreTicket(ticket.key, draft) }
        case .card: act(ticket.key, .tickets, "A ticket is on the board") { _ = try await $0.cardTicket(ticket.key) }
        case .schedule: act(ticket.key, .tickets, "In the backlog, by its score") { try await $0.scheduleTicket(ticket.key) }
        case .approve, .refresh: break
        }
    }

    func run(_ action: ComplianceKeys.Action) {
        switch action {
        case .refresh: ops.refresh(view: .compliance)
        case .lineDown: scrolled += 1
        case .lineUp: scrolled -= 1
        case .edit: if let draft { sheet = .editCompliance(draft) }
        case .ignore: if let draft { act(draft.id, .compliance, "Ignored: kept, never posted") { _ = try await $0.ignoreCompliance(draft) } }
        case .approve, .repo: break
        }
    }

    func run(_ action: EconomyKeys.Action) {
        switch action {
        case .refresh: ops.refresh(view: .economy)
        case .importRuns:
            guard let repo = ops.economyRepo else { return }
            start(.economyImport, input: [:], repo: repo, about: repo.label)
        case .restore:
            guard let row, let tool = row.tool, let repo = ops.economyRepo else { return }
            act(row.id, .economy, "\(tool.unit) is back in \(tool.pack)") { client in
                guard try await client.restoreMask(tool.pack, unit: tool.unit, repo) else { throw MachineOpsSaid("The Harness doesn't have that tool to restore.") }
            }
        case .drop, .approve: break
        }
    }

    func run(_ action: RepoKeys.Action) {
        switch action {
        case .refresh: ops.refresh(view: .repos)
        case .check: sheet = .check
        case .propose: if let repo { sheet = .propose(repo.repo) }
        case .prove:
            guard let repo else { return }
            Task { if let why = await ops.prove(repo.repo) { said = why } }
        case .setUp: break
        }
    }

    /// Sends one act and says how it went.
    func act(_ id: String, _ part: MachineOpsDomain.PartName, _ done: String, _ work: @escaping (MachineClient) async throws -> Void) {
        said = nil
        Task { said = await ops.act(on: id, part, work) ?? done }
    }

    func start(_ kind: MachineJob.Kind, input: [String: WireValue], repo: OpsRepo?, about: String) {
        Task { said = await ops.start(kind, input: input, repo: repo, about: about) ?? "\(kind.title) started" }
    }

    func openLog(task: String, title: String) { sheet = .log(task: task, title: title) }

    // MARK: What asks first

    /// "The Harness's sign-in": who an outward act is sent as.
    private static let account = "the Harness's sign-in"
    /// Past this a prompt says how long the text is; the inspector has all of it.
    private static let promptText = 400

    private static func textFact(_ label: String, _ text: String) -> KeyPrompt.Fact {
        let fits = text.count <= promptText && text.filter { $0 == "\n" }.count < 8
        return .init(label: label, value: fits ? text : "\(text.count.formatted()) characters, whole on the right")
    }

    var declinePrompt: KeyPrompt? {
        guard let item else { return nil }
        return .destroy(MachineItemTarget(id: item.id, name: "“\(item.title)”"), question: "Decline “\(item.title)”?",
                        facts: [.init(label: "Reports", value: item.reports), .init(label: "Then", value: "It leaves the backlog")], verb: "Decline", as: nil,
                        stillValid: { t in self.ops.backlog.value?.contains { $0.id == t.id } == true }) { t in
            self.act(t.id, .backlog, "Declined") { try await $0.backlog(.decline, t.id) }
        }
    }

    var ticketPrompt: KeyPrompt? {
        guard let ticket, let draft = ticketDraft else { return nil }
        let target = MachineItemTarget(id: ticket.key, name: ticket.keyLabel, stamp: draft.hash)
        let splits = draft.isSplit && !draft.children.isEmpty
        let facts: [KeyPrompt.Fact] = splits
            ? [.init(label: "Then", value: ticket.effect(of: draft)), .init(label: "Tickets", value: draft.children.map(\.line).joined(separator: "\n"))]
            : [.init(label: "Draft", value: draft.kindLabel), Self.textFact("Text", draft.text)]
        return KeyPrompt(target, question: splits ? "Create \(OpsText.count(draft.children.count, "ticket")) in \(ticket.splitTarget ?? "its own project")?" : "Post this draft to \(ticket.keyLabel)?",
                         facts: facts, verb: splits ? "Create" : "Post", as: Self.account, accepts: .yOnly,
                         stillValid: { t in self.ops.tickets.value?.first { $0.key == t.id }?.waiting.contains { $0.hash == t.stamp } == true }) { t, _ in
            self.act(t.id, .tickets, splits ? "Created" : "Posted to \(t.name)") { try await $0.approveTicket(t.id, draft) }
        }
    }

    var compliancePrompt: KeyPrompt? {
        guard let draft else { return nil }
        let target = MachineItemTarget(id: draft.id, name: "“\(draft.title)”", stamp: draft.hash)
        return KeyPrompt(target, question: draft.targets.count > 1 ? "Post to \(draft.targets.count) places?" : "Post to \(draft.goesTo)?",
                         facts: [.init(label: "Draft", value: draft.title)] + draft.targets.enumerated().map { .init(label: $0.offset == 0 ? "To" : "And to", value: $0.element.label) } + [Self.textFact("Text", draft.text)],
                         verb: "Post", as: Self.account, accepts: .yOnly,
                         stillValid: { t in self.ops.drafts.value?.contains { $0.id == t.id && $0.hash == t.stamp && $0.isWaiting } == true }) { t, _ in
            self.act(t.id, .compliance, "Posted to \(draft.goesTo)") { _ = try await $0.approveCompliance(draft) }
        }
    }

    /// A questionnaire's other wiki: the list comes from the machine as it opens.
    func repoPrompt() -> KeyPrompt? {
        guard let draft else { return nil }
        let target = MachineItemTarget(id: draft.id, name: "“\(draft.title)”", stamp: draft.hash)
        let prompt = KeyPrompt(target, question: "Answer it again from which wiki?", verb: "Answer", accepts: .yOrReturn,
                               body: .pick(.init(options: [], search: .filter("Find a repository"), status: "Reading…")),
                               stillValid: { t in self.ops.drafts.value?.contains { $0.id == t.id && $0.hash == t.stamp } == true }) { t, reply in
            guard case .pick(let raw) = reply else { return }
            let repo = OpsRepo(raw)
            self.act(t.id, .compliance, "Answered again from \(repo.label)") { _ = try await $0.answerCompliance(t.id, from: repo) }
        }
        Task {
            do {
                let repos = try await ops.ask { try await $0.complianceRepos() } ?? []
                desk.offer(repos.map { .init(id: $0.raw, title: $0.label, off: $0 == draft.repo ? "it was answered from this one" : nil) },
                           status: repos.isEmpty ? "The Harness knows no repository" : nil, for: prompt.id)
            } catch {
                desk.offer([], status: MachineOpsDomain.words(error), for: prompt.id)
            }
        }
        return prompt
    }

    var dropPrompt: KeyPrompt? {
        guard let row, case .fact(let fact) = row.kind, let repo = ops.economyRepo else { return nil }
        return .destroy(MachineItemTarget(id: row.id, name: "the fact"), question: "Drop this fact about \(repo.label)?",
                        facts: [.init(label: "Fact", value: fact.text), .init(label: "Then", value: "It is never told again, nor learned again")], verb: "Drop", as: nil,
                        stillValid: { t in self.ops.economyRepo == repo && self.ops.economy.value?.rows.contains { $0.id == t.id && $0.dropOff == nil } == true }) { t in
            self.act(t.id, .economy, "Dropped") { client in
                guard try await client.dropFact(fact.id, repo) else { throw MachineOpsSaid("The Harness doesn't hold that fact.") }
            }
        }
    }

    var maskPrompt: KeyPrompt? {
        guard let row, let pack = row.tool?.pack, row.approveOff == nil, let repo = ops.economyRepo else { return nil }
        let tools = ops.economy.value?.proposed(pack) ?? []
        return KeyPrompt(MachineItemTarget(id: row.id, name: "\(pack)'s proposal", stamp: tools.joined(separator: "\n")),
                         question: "Leave \(OpsText.list(tools)) out of \(pack)'s runs?",
                         facts: [.init(label: "Repository", value: repo.label), .init(label: "Then", value: "Its next run starts without \(tools.count == 1 ? "it" : "them"); restore brings one back")],
                         verb: "Approve", accepts: .yOrReturn,
                         stillValid: { t in self.ops.economyRepo == repo && self.ops.economy.value?.proposed(pack).joined(separator: "\n") == t.stamp }) { t, _ in
            self.act(t.id, .economy, "\(pack)'s next run starts without \(OpsText.list(tools))") { client in
                guard try await client.approveMask(pack, repo) else { throw MachineOpsSaid("The Harness has no proposal for that pack any more.") }
            }
        }
    }

    /// The base image of the repository in focus: named with the image, in the key's own answer.
    var basePrompt: KeyPrompt? { floorPick?.health.flatMap(basePrompt) }

    func basePrompt(_ health: RepoHealth) -> KeyPrompt? {
        guard let pending = health.pending else { return nil }
        let repo = health.repo
        return KeyPrompt(MachineItemTarget(id: repo.raw, name: "\(repo.label)'s base", stamp: pending.key),
                         question: "Approve \(repo.label)'s \(pending.isBase ? "base image" : "Dockerfile")?",
                         facts: [.init(label: pending.isBase ? "Image" : "Dockerfile", value: pending.label)]
                             + (pending.changed ? [.init(label: "Changed", value: "It isn't the one you approved before")] : [])
                             + [.init(label: "Then", value: pending.warning)],
                         verb: "Approve", accepts: .yOnly,
                         stillValid: { t in self.ops.repos.value?.first { $0.repo == repo }?.pending?.key == t.stamp }) { t, _ in
            self.act(t.id, .repos, "Approved \(pending.label)") { try await $0.approveBase(repo, base: pending.key) }
        }
    }

    func setUpPrompt(_ repo: OpsRepo) -> KeyPrompt {
        KeyPrompt(MachineItemTarget(id: repo.raw, name: repo.label), question: "Set up \(repo.label)?",
                  facts: [.init(label: "Starts", value: "A setup ticket; its one gate is the proposed luna.yaml")], verb: "Set up", accepts: .yOrReturn,
                  stillValid: { t in self.ops.repos.value?.contains { $0.id == t.id } == true }) { t, _ in
            self.act(t.id, .repos, "A setup ticket for \(t.name) started") { _ = try await $0.setUpRepo(repo) }
        }
    }

    var cardPrompt: KeyPrompt? {
        guard let report else { return nil }
        let text = report.report.ticket(link: report.link)
        return KeyPrompt(MachineItemTarget(id: report.id, name: "the report"), question: "Make a ticket from this report?",
                         facts: [.init(label: "Title", value: text.title), .init(label: "Repository", value: report.repo?.label ?? "None")], verb: "Make a ticket", accepts: .yOrReturn,
                         stillValid: { t in self.ops.reports.contains { $0.id == t.id } }) { _, _ in
            Task {
                switch await self.ops.makeTicket(of: report) {
                case .success: self.said = "“\(text.title)” is a ticket now"
                case .failure(let problem): self.said = problem.message
                }
            }
        }
    }

    private var pool: OpsPool? { ops.floor.value?.health?.pool }

    func slotsPrompt(_ max: Int) -> KeyPrompt {
        let now = pool?.max
        return KeyPrompt(MachineItemTarget(id: "pool", name: "the pool", stamp: now.map(String.init) ?? ""), question: "Run \(OpsText.count(max, "stage")) at once?",
                         facts: [.init(label: "Now", value: now.map { OpsText.count($0, "slot") } ?? "Not read")], verb: "Set \(OpsText.count(max, "slot"))", accepts: .yOrReturn,
                         stillValid: { t in (self.pool?.max).map(String.init) ?? "" == t.stamp }) { _, _ in
            self.act("pool", .floor, OpsText.count(max, "slot") + " now") { _ = try await $0.setSlots(max) }
        }
    }

    var drainPrompt: KeyPrompt {
        KeyPrompt(MachineItemTarget(id: "pool", name: "the pool"), question: "Take no new work?",
                  facts: [.init(label: "Running", value: pool.map { "\(OpsText.count($0.active, "stage")) finish\($0.active == 1 ? "es" : "")" } ?? "They finish"), .init(label: "Queue", value: "It waits until you resume")],
                  verb: "Take no new work", accepts: .yOrReturn, stillValid: { _ in self.pool?.draining != true }) { _, _ in
            self.act("pool", .floor, "Taking no new work; what runs finishes") { _ = try await $0.drain() }
        }
    }

    func resumeWork() { act("pool", .floor, "Taking new work again") { _ = try await $0.resumeWork() } }

    // MARK: Commands

    /// The `:` commands of no risk that make sense here; what doesn't says where it does.
    func command(_ command: PaletteCommand) -> PaletteProblem? {
        switch command {
        case .view(let scope):
            if let target = MachineView.allCases.first(where: { $0.scope == scope }) { view = target; return nil }
            switch scope {
            case .inbox, .digest: nav.showInbox()
            case .slack: nav.showInbox(tab: "slack")
            case .pulls: nav.showGit()
            default: return .init("That isn't here.")
            }
        case .resume:
            if let off = ops.offline { return .init(off.sentence) }
            resumeWork()
        case .filter(let text):
            guard view.find != nil else { return .init("There is nothing to filter here.") }
            query = text
        case .design(.spec(let link)): sheet = .job(.init(kind: .designSpec, text: link, repo: repos.first))
        case .design(.audit(let target)): sheet = .job(.init(kind: .designAudit, text: target, repo: repos.first))
        case .report:
            guard !ops.reports.isEmpty else { return .init("No report is waiting.") }
            view = .design
        case .help: return .init("Press ? for every key here.")
        case .new, .open, .group, .fold, .unfold, .start, .repo, .finding, .context, .jira: return .init("That is the board's: open it there.")
        case .setup, .slots, .drain, .whole, .dismiss, .waive, .accept, .ticketEdit, .dedup, .duplicateOf, .undoDuplicate: return .init("That asks first.")
        }
        return nil
    }

    func ask(_ command: PaletteCommand) -> Result<KeyPrompt, PaletteProblem> {
        if let off = ops.offline { return .failure(.init(off.sentence)) }
        switch command {
        case .slots(let max): return .success(slotsPrompt(max))
        case .drain: return .success(drainPrompt)
        case .setup(let name):
            let found = repos.filter { $0.label.localizedCaseInsensitiveContains(name) }
            let exact = found.filter { $0.label.caseInsensitiveCompare(name) == .orderedSame || $0.label.lowercased().hasSuffix("/" + name.lowercased()) }
            guard let repo = exact.count == 1 ? exact[0] : found.count == 1 ? found[0] : nil else {
                return .failure(.init(found.isEmpty ? "The Harness knows no repository named \(name)." : "Several are named like it: \(OpsText.list(found.map(\.label)))."))
            }
            return .success(setUpPrompt(repo))
        case .ticketEdit: return .failure(.init("Press e on a ticket: its draft opens to change."))
        default: return .failure(.init("That is the board's: open it there."))
        }
    }
}

/// A refusal in Luna's own words, where the machine answered without one.
struct MachineOpsSaid: LocalizedError {
    let errorDescription: String?
    init(_ words: String) { errorDescription = words }
}

/// Minutes of work, asked for in a sheet: what each kind needs.
struct MachineJobForm: Equatable {
    var kind: MachineJob.Kind
    var text = ""
    var repo: OpsRepo?

    /// The field's name and hint; nil where there is none.
    var field: (label: String, hint: String)? {
        switch kind {
        case .designSpec: ("Figma link", "https://www.figma.com/design/…")
        case .designAudit: ("QA target", "staging")
        case .releaseNotes: ("Tag", "v2.4.0")
        case .changeEvidence: ("Period", "2026-11")
        case .statusReport: ("Week", "2026-W48, or empty for this one")
        case .accessReview: ("Organisation", "acme")
        case .economyImport, .dockerCleanup, .unknown: nil
        }
    }

    var needsRepo: Bool { [.designSpec, .designAudit, .releaseNotes, .changeEvidence].contains(kind) }

    /// Why it can't start yet; nil when it can.
    var missing: String? {
        if needsRepo, repo == nil { return "Pick a repository" }
        let text = text.trimmingCharacters(in: .whitespaces)
        if kind == .statusReport { return nil }
        if text.isEmpty { return field.map { "\($0.label) is empty" } }
        if kind == .designSpec, URL(string: text)?.host()?.hasSuffix("figma.com") != true { return "That isn't a Figma link" }
        return nil
    }

    var input: [String: WireValue] {
        let text = text.trimmingCharacters(in: .whitespaces)
        return switch kind {
        case .designSpec: ["link": .string(text)]
        case .designAudit: ["target": .string(text)]
        case .releaseNotes: ["tag": .string(text)]
        case .changeEvidence: ["period": .string(text)]
        case .statusReport: text.isEmpty ? [:] : ["week": .string(text)]
        case .accessReview: ["org": .string(text)]
        case .economyImport, .dockerCleanup, .unknown: [:]
        }
    }

    var about: String { text.trimmingCharacters(in: .whitespaces) }
    static let compliance: [MachineJob.Kind] = [.changeEvidence, .releaseNotes, .statusReport, .accessReview]
}
#endif
