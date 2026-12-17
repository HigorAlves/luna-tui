import Foundation
import LunaCore
import LunaMachine
import BuddyEngine
import LunaDesign
import Observation

// MARK: - Live

extension NotchSessions {
    /// The list from what Luna holds now: the mod's sessions, Luna's own, the
    /// board's tickets for their runs and git's branches. Uncached and
    /// read-everything: views read `NotchSessionsLive`, which keeps it.
    @MainActor static func live(_ state: IslandState = .shared, board: [String: BoardFacts]? = nil, began: [UUID: Date] = [:],
                                now: Date = Date(), store: AgentSessionStore = .shared, git: SessionGitContext = .shared,
                                boards: BoardStore = .shared) -> [NotchSession] {
        list(tasks: state.tasks, runs: AgentSessionStore.listed(store.sessions), board: board ?? boardRead(now, from: boards),
             branches: git.contexts.mapValues(\.branch), dismissed: state.dismissedDone, began: began,
             names: state.sessionNames, now: now)
    }

    /// Where the board's facts come from: the board, or a test's.
    /// A test's own reading of the board, in place of the store's.
    @MainActor static var boardSource: ((Date) -> [String: BoardFacts])?

    @MainActor static func boardRead(_ now: Date, from boards: BoardStore) -> [String: BoardFacts] {
        if let boardSource { return boardSource(now) }
        return boardFacts(boards.board, day: MachinePanes.budgets.day, now: now)
    }

    /// Each open run's ticket, phase, the machine's day spend against its day budget (none without one) and stage clock, by its agent's session id.
    nonisolated static func boardFacts(_ board: Board, day: MachineBudget? = nil, now: Date) -> [String: BoardFacts] {
        var facts: [String: BoardFacts] = [:]
        for t in board.tasks where !t.isDone {
            guard let run = t.runs.last, run.endedAt == nil, let sid = run.agentSessionId else { continue }
            var f = BoardFacts(ticket: board.displayId(of: t))
            if let i = run.phaseIndex, let n = run.totalPhases, n > 0 { f.phase = .init(name: run.phase, index: i, total: n) }
            if let day, let limit = day.limitUsd, limit > 0 { f.spend = .cost(spent: day.spentUsd, limit: limit) }
            let stage = BoardClocks.clocks(t, now: now).first { if case .stage = $0.kind { true } else { false } }
            if let stage, let e = stage.elapsed, let l = stage.limit { f.clock = .clock(stage: stage.label, elapsed: e, limit: l) }
            facts[sid] = f
        }
        return facts
    }

    /// The session the view shows: the one opened, else the focused one,
    /// else the first. Either may name a Luna run by its task's id.
    nonisolated static func current(_ list: [NotchSession], opened: String?, focused: String?) -> NotchSession? {
        list.first { $0.answers(to: opened) } ?? list.first { $0.answers(to: focused) } ?? list.first
    }

    /// What a terminal session's done turn did: no diffs reach Luna, only its
    /// turn's time, cost and reply.
    nonisolated static func finish(task: AgentTask?, conversation: [ConversationMessage]?) -> SessionFeed.Finish {
        var f = SessionFeed.Finish()
        f.worked = task?.lastTurnSeconds.map(TimeInterval.init)
        f.spent = task?.costUSD
        let reply = conversation?.last { $0.role == .assistant }?.text
        f.lastLine = reply.map(SessionFeed.firstLine) ?? task?.notice ?? task?.steps.last
        return f
    }
}

/// The notch's sessions, kept (NotchSessions2 "The list"): the Sessions tab,
/// the session view and its done view read `list`, which changes only when a
/// row would, never at the stream's beat. A reply streams into `sessions` 30
/// times a second (`AgentSessionStore.streamBeat`); a busy run's row shows
/// its tool line and turn clock, which hold still while it does, so the list
/// is worked out again but not handed on. The board's facts are read when the
/// board changes (or a minute on, for the clocks), a done turn's numbers once
/// per turn, and each Luna run's own value is handed only to the view showing
/// it (`run(_:)`). Nothing is polled: Observation says when a source changed.
@MainActor
@Observable
final class NotchSessionsLive {
    static let shared = NotchSessionsLive()

    /// Every session, in `NotchSessions.list`'s order: assigned only when it changes.
    private(set) var list: [NotchSession] = []

    /// One Luna-run session, for the view showing it: assigned only when it
    /// changes, so another session streaming draws nothing here.
    @MainActor
    @Observable
    final class Run {
        fileprivate(set) var session: AgentSession?
        /// An edit's counts, by its call: worked out once, not at every beat.
        @ObservationIgnored private var edits: [String: (lines: Int, added: Int, removed: Int)] = [:]

        init(_ session: AgentSession?) { self.session = session }

        func counts(_ t: ToolRecord) -> (added: Int, removed: Int) {
            if let e = edits[t.id], e.lines == t.diff.count { return (e.added, e.removed) }
            let c = Diff.counts(t.diff)
            edits[t.id] = (t.diff.count, c.added, c.removed)
            return c
        }
    }

    /// How long the board's facts stand before a list update reads them again (the stage clocks move).
    nonisolated static let boardShelfLife: TimeInterval = 60

    @ObservationIgnored private let state: IslandState
    @ObservationIgnored private let store: AgentSessionStore
    @ObservationIgnored private let git: SessionGitContext
    @ObservationIgnored private let boards: BoardStore
    @ObservationIgnored private var runs: [UUID: Run] = [:]
    @ObservationIgnored private var board: [String: NotchSessions.BoardFacts] = [:]
    @ObservationIgnored private var boardRead: Date? = nil
    /// When each busy run's turn was first seen under way.
    @ObservationIgnored private var began: [UUID: Date] = [:]
    /// A done run's numbers, kept for its turn: `finish` compiles regexes over its tools.
    @ObservationIgnored private var finishes: [UUID: (key: FinishKey, finish: SessionFeed.Finish)] = [:]
    /// Which watch is current: an older one's call is let go.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var boardGeneration = 0
    /// How many times the list was worked out (tests).
    @ObservationIgnored private(set) var updates = 0

    private struct FinishKey: Equatable {
        let count: Int
        let last: UUID?
        let turn: TurnSummary?
        let cost: Double?
    }

    init(state: IslandState = .shared, store: AgentSessionStore = .shared, git: SessionGitContext = .shared, boards: BoardStore = .shared) {
        self.state = state
        self.store = store
        self.git = git
        self.boards = boards
        update()
    }

    /// The view showing one Luna-run session reads it here. Each listed run
    /// has one already (`update`): asking never reads the store from a body.
    func run(_ id: UUID) -> Run {
        if let r = runs[id] { return r }
        let r = Run(nil)
        runs[id] = r
        return r
    }

    /// Everything read again now, the board's facts too: a test that changed
    /// a source by hand, or the snapshot.
    func refresh(now: Date = Date()) {
        boardRead = nil
        update(now: now)
    }

    /// Works the list out from its sources and watches them for the next change.
    func update(now: Date = Date()) {
        updates += 1
        if boardRead.map({ now.timeIntervalSince($0) > Self.boardShelfLife }) ?? true { readBoard(now) }
        generation += 1
        let g = generation
        let sources = withObservationTracking {
            (tasks: state.tasks, runs: AgentSessionStore.listed(store.sessions), branches: self.git.contexts.mapValues(\.branch),
             dismissed: state.dismissedDone, conversations: state.conversations)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == g else { return }
                self.update()
            }
        }
        for r in sources.runs {
            if r.isBusy { if began[r.id] == nil { began[r.id] = now } } else { began[r.id] = nil }
        }
        var next = NotchSessions.list(tasks: sources.tasks, runs: sources.runs, board: board, branches: sources.branches,
                                      dismissed: sources.dismissed, began: began, now: now)
        for i in next.indices where next[i].done {
            if let id = next[i].lunaId, let run = sources.runs.first(where: { $0.id == id }) {
                next[i].finish = finish(run)
            } else {
                let task = sources.tasks.first { $0.id == next[i].id }
                next[i].finish = NotchSessions.finish(task: task, conversation: sources.conversations[next[i].agentSessionId ?? ""])
            }
        }
        let alive = Set(sources.runs.map(\.id))
        began = began.filter { alive.contains($0.key) }
        finishes = finishes.filter { alive.contains($0.key) }
        for r in sources.runs {
            if let box = runs[r.id] {
                if box.session != r { box.session = r }
            } else {
                runs[r.id] = Run(r)
            }
        }
        runs = runs.filter { alive.contains($0.key) }
        if next != list { list = next }
    }

    private func readBoard(_ now: Date) {
        boardGeneration += 1
        let g = boardGeneration
        board = withObservationTracking { NotchSessions.boardRead(now, from: boards) } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.boardGeneration == g else { return }
                self.boardRead = nil
                self.update()
            }
        }
        boardRead = now
    }

    private func finish(_ run: AgentSession) -> SessionFeed.Finish {
        let key = FinishKey(count: run.messages.count, last: run.messages.last?.id, turn: run.lastTurn, cost: run.costUSD)
        if let kept = finishes[run.id], kept.key == key { return kept.finish }
        let f = SessionFeed.finish(run.messages, turn: run.lastTurn, cost: run.costUSD)
        finishes[run.id] = (key, f)
        return f
    }
}
