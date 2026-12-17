import SwiftUI

/// Home, as NotchHome draws it: the sessions on the left — several as small
/// Live Activities, one as the hero with its stage stepper, none as the day
/// in three numbers — and Up next on the right, each line led by its time
/// and ending in its one action. The Digest line says what happened while
/// you were away (NotchDecisions 7).
struct HomeView: View {
    var state: IslandState
    @Environment(PomodoroEngine.self) private var engine
    @Environment(InboxMachine.self) private var machine
    @Environment(InboxNeeds.self) private var needs
    @Environment(BoardStore.self) private var boardStore
    @Environment(RunController.self) private var runs
    @Environment(WritingCoach.self) private var coach: WritingCoach?
    @Environment(SnapService.self) private var snap

    var body: some View {
        // "In 8 m" moves with the clock, not with any state.
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            let focusToday = Self.focusTodayMinutes(engine)
            HStack(spacing: 10) {
                SessionsCard(state: state, now: timeline.date, focusedMinutes: Int(focusToday))
                    .frame(width: Self.leadWidth(islandWidth: IslandConst.expandedWidth))
                // Everything Up next reads is read here, every half minute or
                // as it changes, and handed down: read beside the countdown,
                // the history, the Inbox and the board were scanned on every
                // tick of it.
                UpNextNow(state: state, engine: engine, inputs: upNextInputs(now: timeline.date, focusTodayMinutes: focusToday),
                          digest: InboxMachine.away(machine: machine.digestLine, local: state.digestLine),
                          digestIsMachines: machine.digestLine != nil)
            }
            .padding(.leading, IslandConst.contentLeading - 10 - IslandContentView.sideInset)
            .padding(.trailing, 4)
            .padding(.bottom, 2)
        }
    }

    /// Up next's inputs at `now`, all but the countdown.
    private func upNextInputs(now: Date, focusTodayMinutes: Double) -> UpNext.Inputs {
        var inputs = state.upNextInputs(focusRemaining: nil, focusTodayMinutes: focusTodayMinutes, now: now,
                                        needs: needs, engine: engine, board: boardStore, coach: coach, snap: snap)
        let sessions = HomeNow.running(state.claudeSessions)
        let quiet = sessions.isEmpty
        if quiet {
            // Nothing running: Up next offers what to start.
            let board = boardStore.board
            inputs.readyTicket = HomeNow.readyTicket(board: board) { runs.canStart($0) }
                .map { ($0.id, board.displayId(of: $0) ?? $0.title, $0.priority) }
            // A Start pressed here that did not launch says why on its line.
            inputs.readyNote = inputs.readyTicket.map { r in
                HomeNow.startOutcome(r.id, gateAsks: runs.gateQuestion?.task,
                                     error: runs.lastError.map { (task: $0.task, message: $0.message) }, queued: runs.queued)
            }
            inputs.offersFocus = !engine.focusInProgress
        }
        // One session: the plan's limit line stays beside the hero.
        inputs.pinLimit = sessions.count == 1
        return inputs
    }

    /// The sessions card's width: the board's 330 of the 710 points the two
    /// cards share at 820, kept as that share of the island's width.
    nonisolated static func leadWidth(islandWidth: CGFloat) -> CGFloat {
        let shared = islandWidth - (IslandConst.contentLeading - 10) - 14
        return (shared * 330 / 710).rounded()
    }

    /// Minutes focused today, from the history alone: nothing that moves
    /// with the timer's tick.
    static func focusTodayMinutes(_ engine: PomodoroEngine) -> Double {
        engine.store.lastSevenDays().last?.minutes ?? 0
    }
}

/// Up next at a moment. A view of its own for the one line that ticks: while
/// a focus session runs it shows the countdown, so this body runs once a
/// second and reads only the countdown; the rest is handed in.
private struct UpNextNow: View {
    var state: IslandState
    var engine: PomodoroEngine
    let inputs: UpNext.Inputs
    let digest: String?
    var digestIsMachines = false

    var body: some View {
        let focusing = engine.isRunning && engine.phase == .focus
        var inputs = inputs
        inputs.focusRemaining = focusing ? engine.display : nil
        // A focus paused is offered back (Resume), never a new one over it.
        if engine.focusInProgress, !engine.isRunning { inputs.focusPaused = engine.display }
        return UpNextCard(state: state, lines: UpNext.lines(inputs), digest: digest, digestIsMachines: digestIsMachines)
    }
}

extension IslandState {
    /// Everything Up next reads from the island's state, at `now`.
    func upNextInputs(focusRemaining: String?, focusTodayMinutes: Double, now: Date,
                      needs inboxNeeds: InboxNeeds = .shared, engine: PomodoroEngine = .shared, board store: BoardStore = .shared,
                      coach: WritingCoach? = .shared, snap: SnapService = .shared) -> UpNext.Inputs {
        let needs = inboxNeeds.snapshot
        let first = needs.items.first
        let machine = first == nil ? needs.machine?.first.map { InboxMachine.next($0, board: needs.board) } : nil
        return UpNext.Inputs(events: calendarEvents,
                             github: githubSnapshot,
                             fiveHour: rateLimits.first { $0.kind == "five_hour" },
                             focusRemaining: focusRemaining,
                             focusTodayMinutes: focusTodayMinutes,
                             news: integrationNews(now: now),
                             writingRecap: coach?.dueRecap(now: now),
                             deskOffer: snap.deskOffer,
                             planNow: planNow,
                             nextTimebox: Self.nextTimebox(now: now, store: store),
                             leftToday: Self.leftToday(store: store),
                             inbox: Inbox.needsYou(),
                             inboxItem: first,
                             inboxPriority: (first?.taskId ?? machine?.ticket).flatMap { store.task($0)?.priority } ?? .none,
                             inboxMachine: machine,
                             focusMinutes: Int(engine.config.focusMinutes),
                             focusSessionsToday: engine.store.lastSevenDays().last?.sessions ?? 0,
                             focusGoal: engine.config.sessionsBeforeLongBreak,
                             now: now)
    }

    /// The board's next timebox today, after now, and its length.
    static func nextTimebox(now: Date, store: BoardStore = .shared) -> (title: String, at: Date, minutes: Int?)? {
        let start = Calendar.current.startOfDay(for: now)
        return store.board.tasks
            .filter { $0.day == store.today && !$0.isDone && $0.startMinute != nil }
            .compactMap { t in Calendar.current.date(byAdding: .minute, value: t.startMinute!, to: start).map { (t.title, $0, t.estimateMinutes) } }
            .filter { $0.1 > now }.min { $0.1 < $1.1 }
    }

    static func leftToday(store: BoardStore = .shared) -> (count: Int, minutes: Int)? {
        let s = TodayAgenda.summary(board: store.board, today: store.today)
        return s.left > 0 ? (s.left, s.minutesLeft) : nil
    }

    /// Today's spend, from the usage the Sessions tab charts.
    func spentToday(now: Date = Date()) -> Double {
        let key = UsageTracker.dayString(from: now)
        return usageDays.first { $0.date == key }?.cost ?? 0
    }
}
