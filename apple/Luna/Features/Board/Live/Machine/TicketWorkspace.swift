import Foundation
import LunaMachine
import Observation

/// A ticket's page at work: what is read of it while it shows (its detail, its
/// branch's diff, the engines), the section shown, and what you type in it. Held
/// while the page is open; nothing of it is kept, or read again by a timer.
@MainActor
@Observable
final class TicketWorkspace {
    let id: UUID
    @ObservationIgnored let source: any MachineTicketsSource
    @ObservationIgnored let verbs: TicketVerbs
    private(set) var detail: TicketDetail?
    private(set) var diff: TicketDiff?
    /// The journey's stages, read with the page; and the timeline in the view its tab shows, read when the tab opens.
    private(set) var stages: TaskTimeline?
    private(set) var everything: TaskTimeline?
    /// What couldn't be read of the timeline.
    private(set) var timelineProblem: String?
    /// The pull request's live facts, read when its tab opens: never polled.
    private(set) var pr: TaskPrRead?
    private(set) var prProblem: String?
    private(set) var packs: [TicketPack] = []
    private(set) var engines: [TicketEngine] = []
    /// The pull request of each part of a split ticket, read with the page.
    private(set) var partPRs: [String: TicketPart.PR] = [:]
    /// What couldn't be read, in the machine's words.
    private(set) var problem: String?
    /// The section picked; nil: the one the ticket's state opens on.
    var picked: TicketSection?
    /// Everything on the page, Stages in the narrow inspector.
    var timelineMode: TaskTimelineMode { didSet { if oldValue != timelineMode { loadTimeline() } } }
    /// The page draws the journey strip, so it reads the stages with the ticket; the inspector doesn't.
    @ObservationIgnored let drawsJourney: Bool
    var row = 0
    /// Triage's questions answered here, by question.
    var answers: [String: String] = [:]
    var comment = ""
    /// The diff's file shown, and its patch.
    var file: String?
    private(set) var patch: TicketDiff?
    /// The patches of the files the review's line comments are on, read once each when the review is shown.
    var reviewPatches: [String: ReviewPatch] = [:]
    /// The reference tab is on, and whether they are folded.
    private var referenceId: String?
    var foldsReferences = false
    /// Left: what comes after isn't kept.
    @ObservationIgnored private(set) var isClosed = false
    @ObservationIgnored private var readSeq: Int?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private let artifacts: TicketArtifacts

    init(id: UUID, source: any MachineTicketsSource, verbs: TicketVerbs, detail: TicketDetail? = nil, diff: TicketDiff? = nil, packs: [TicketPack] = [], engines: [TicketEngine] = [],
         drawsJourney: Bool = true, stages: TaskTimeline? = nil, everything: TaskTimeline? = nil, pr: TaskPrRead? = nil,
         artifacts: TicketArtifacts = .shared) {
        self.artifacts = artifacts
        self.id = id
        self.drawsJourney = drawsJourney
        timelineMode = drawsJourney ? .everything : .stages
        self.stages = stages
        self.everything = everything
        self.pr = pr
        self.source = source
        self.verbs = verbs
        self.detail = detail
        self.diff = diff
        self.packs = packs
        self.engines = engines
        patch = diff
        file = diff?.files.first?.path
        readSeq = detail?.task.seq
    }

    var ticket: MachineTicket? { source.tickets[MachineBoardMap.wire(id)] }

    var rail: [TicketSection] { ticket.map { TicketSection.rail($0, detail, hasDiff: diff?.files.isEmpty == false) } ?? [] }

    /// The section shown: the picked one while the ticket has it.
    var section: TicketSection {
        guard let ticket else { return .activity }
        let rail = rail
        if let picked, rail.contains(picked) { return picked }
        let opening = TicketSection.opening(ticket)
        return rail.contains(opening) ? opening : .activity
    }

    /// How many rows the section has to pick from.
    var rows: Int {
        guard let ticket else { return 0 }
        return switch section {
        case .runs: detail?.runs.count ?? 0
        case .diff: diff?.files.count ?? 0
        case .evidence: detail?.artifacts.count ?? 0
        case .tests: detail?.tests?.cases.count ?? 0
        case .design: detail.flatMap(DesignPage.init)?.frames.count ?? 0
        case .engines: EnginesPage(ticket, detail, packs: packs, engines: engines).rows.count
        default: 0
        }
    }

    /// What it points to (`TicketReference`), a ticket by its name here.
    var references: [TicketReference] {
        guard let ticket else { return [] }
        return TicketReference.all(ticket, detail) { [source, verbs] id in source.tickets[id].map(verbs.name) }
    }

    var reference: TicketReference? { referenceId.flatMap { id in references.first { $0.id == id } } }

    /// The parts of a split ticket (`TicketParts`); none for any other.
    var parts: [TicketPart] { ticket.map { TicketParts.rows($0, tickets: source.tickets, prs: partPRs) } ?? [] }

    func nextReference() {
        let all = references
        guard !all.isEmpty else { return }
        foldsReferences = false
        let at = all.firstIndex { $0.id == referenceId }
        referenceId = all[at.map { ($0 + 1) % all.count } ?? 0].id
    }

    func pick(_ section: TicketSection) {
        referenceId = nil
        picked = section
        row = 0
        loadLazy()
    }

    func step(_ by: Int) { pick(section.step(by, in: rail)) }

    /// What a tab reads when it opens, and again each time the ticket changes while it shows.
    private func loadLazy() {
        if section == .timeline { loadTimeline() }
        if section == .activity { loadActivity() }
        if section == .pr { loadPR() }
    }

    func loadTimeline() {
        guard let ticket, source.refusal == nil else { return }
        let id = ticket.id, mode = timelineMode
        // The page already holds the whole journey: Stages only is a fold of it.
        if drawsJourney, everything != nil, !isClosed, readSeq == ticket.seq { return }
        Task { [weak self] in
            do {
                guard let read = try await self?.source.ask({ try await $0.timeline(ticket: id, view: mode == .stages ? .stages : .everything, limit: 200) }), let self, !isClosed else { return }
                if mode == .stages { stages = read } else { everything = read }
                timelineProblem = nil
            } catch { self?.timelineProblem = MachineBacking.words(error) }
        }
    }

    /// The inspector reads the whole journey when Activity shows, and again as the ticket changes; the page has it with the ticket.
    private func loadActivity() {
        guard !drawsJourney, let ticket, source.refusal == nil else { return }
        let id = ticket.id
        Task { [weak self] in
            do {
                guard let read = try await self?.source.ask({ try await $0.timeline(ticket: id, view: .everything, limit: 200) }), let self, !isClosed else { return }
                everything = read
            } catch { self?.timelineProblem = MachineBacking.words(error) }
        }
    }

    func loadPR() {
        guard let ticket, source.refusal == nil else { return }
        let id = ticket.id
        Task { [weak self] in
            do {
                guard let read = try await self?.source.ask({ try await $0.pr(ticket: id) }), let self, !isClosed else { return }
                pr = read
                prProblem = nil
            } catch { self?.prProblem = MachineBacking.words(error) }
        }
    }

    /// The timeline the page shows now: the one its mode asks for.
    var timeline: TaskTimeline? { timelineMode == .stages ? stages ?? everything : everything }

    /// What the journey strip and Activity read: the whole journey, which the page reads with the ticket.
    var journey: TaskTimeline? { everything ?? stages }

    /// Reads what the page shows, once for each version of the ticket.
    func load() {
        isClosed = false
        guard let ticket, source.refusal == nil, readSeq != ticket.seq || detail == nil, reading == nil else { return }
        let seq = ticket.seq, id = ticket.id, branch = ticket.card.branch
        reading = Task { [weak self] in
            do {
                guard let detail = try await self?.source.ask({ try await $0.detail(ticket: id) }) else { return }
                self?.detail = detail
                self?.readSeq = seq
                self?.problem = nil
            } catch { self?.problem = MachineBacking.words(error) }
            if self?.drawsJourney == true, let read = try? await self?.source.ask({ try await $0.timeline(ticket: id, view: .everything, limit: 200) }) { self?.everything = read }
            self?.loadLazy()
            await self?.loadPartPRs(ticket.card.splitInto)
            if branch != nil, let diff = try? await self?.source.ask({ try await $0.diff(ticket: id) }) {
                self?.diff = diff
                if self?.file == nil { self?.file = diff.files.first?.path }
                await self?.loadPatch()
            }
            if self?.packs.isEmpty == true {
                self?.packs = (try? await self?.source.ask { try await $0.packs() }) ?? []
                self?.engines = (try? await self?.source.ask { try await $0.engines() }) ?? []
            }
            guard let self, !Task.isCancelled else { return }
            reading = nil
            // It moved while it was read.
            if self.ticket?.seq != seq { load() }
        }
    }

    /// Each part's pull request, from its detail: one read a part, only for a split ticket. A part not read keeps "No PR yet".
    private func loadPartPRs(_ parts: [String]) async {
        for part in parts {
            guard !isClosed, let detail = try? await source.ask({ try await $0.detail(ticket: part) }) else { continue }
            let pr = detail.pr.flatMap { pr in URL(string: pr.url).map { TicketPart.PR(number: pr.number, url: $0) } }
                ?? detail.ship?.pr.flatMap { pr in URL(string: pr.url).map { TicketPart.PR(number: pr.number, url: $0) } }
            partPRs[part] = pr
        }
    }

    func show(file path: String) {
        file = path
        patch = nil
        Task { await loadPatch() }
    }

    private func loadPatch() async {
        guard let file, let ticket else { return }
        let id = ticket.id
        guard let read = try? await source.ask({ try await $0.diff(ticket: id, file: file) }), self.file == file else { return }
        patch = read
    }

    enum ReviewPatch: Equatable { case reading, text(String), unreadable }

    func loadReviewPatches(for paths: [String]) {
        guard let ticket else { return }
        let id = ticket.id
        for path in Set(paths) where reviewPatches[path] == nil {
            reviewPatches[path] = .reading
            Task { [weak self] in
                let read = try? await self?.source.ask { try await $0.diff(ticket: id, file: path) }
                guard let self, !self.isClosed else { return }
                self.reviewPatches[path] = read?.patch.map { .text($0) } ?? .unreadable
            }
        }
    }

    /// Left: nothing of it is kept.
    func close() {
        isClosed = true
        reading?.cancel()
        reading = nil
        artifacts.clear(ticket: id)
    }

    /// An evidence file of the ticket, opened from its click.
    func open(_ artifact: TicketArtifact, refuse: (String) -> Void) async { await artifacts.open(artifact, of: self, refuse: refuse) }

    func sendAnswers() {
        guard let ticket else { return }
        verbs.answer(ticket, answers)
    }

    /// The decision bar: what the ticket asks, or what it does.
    var status: (text: String, waits: Bool) {
        guard let ticket else { return ("", false) }
        if let question = TicketWords.question(ticket, detail) { return (question, true) }
        if ticket.isStopped { return (StoppedPage(ticket, detail).head, true) }
        if ticket.isUnderWay {
            let now = NowPage(ticket, detail)
            let slices = now.scenarios.isEmpty ? nil : "\(now.scenarios.count { $0.state == "green" }) of \(now.scenarios.count) scenarios"
            let cost = now.spentUsd.map { "$" + String(format: "%.2f", $0) }
            let who = ticket.session.map { $0.agent == .codex ? "Codex" : $0.agent == .apple ? "Apple Intelligence" : "Claude Code" }
            return ([now.waitsForSlot ? "waits for a free slot" : now.title, who ?? now.engine, slices, cost].compactMap { $0 }.joined(separator: " · ").sentence, false)
        }
        return (TicketWords.state(ticket.state).sentence, false)
    }
}
