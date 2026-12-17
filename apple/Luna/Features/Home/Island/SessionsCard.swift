import SwiftUI
import LunaDesign
import BuddyEngine

/// Home's left card (NotchHome): several sessions as small Live Activities —
/// name, live step, phase dots when known, time; a waiting one tinted with
/// its Allow inline — one session as the hero with its stage stepper and its
/// time, and none as the day in three numbers.
struct SessionsCard: View {
    var state: IslandState
    @Environment(BoardStore.self) private var store
    @Environment(RunController.self) private var runs
    @Environment(InboxDeck.self) private var deck
    @Environment(NotchSessionsLive.self) private var live
    /// The clock "finished 5 m ago" is read against; HomeView ticks it.
    var now: Date = Date()
    var focusedMinutes: Int = 0

    enum Layout: Equatable {
        case quiet
        case hero(AgentTask)
        /// The rows shown, and how many more the Sessions tab holds.
        case rows([AgentTask], more: Int)

        static func of(_ sessions: [AgentTask]) -> Layout {
            switch sessions.count {
            case 0: return .quiet
            case 1: return .hero(sessions[0])
            default:
                let sorted = Self.sorted(sessions)
                // Three rows fill the card; past that, two and a count.
                return sorted.count <= 3 ? .rows(sorted, more: 0) : .rows(Array(sorted.prefix(2)), more: sorted.count - 2)
            }
        }
    }

    /// Waiting on you, then stopped, working, finished, idle.
    nonisolated static func rank(_ s: BotState) -> Int {
        switch s {
        case .approval, .question: 0
        case .error, .ratelimit: 1
        case .working, .thinking, .searching: 2
        case .finished: 3
        default: 4
        }
    }

    var body: some View {
        Group {
            // Only sessions at work or waiting on you: an idle one leaves the quiet day.
            switch Layout.of(HomeNow.running(state.claudeSessions)) {
            case .quiet: quiet
            case .hero(let task): hero(task)
            case .rows(let rows, let more): list(rows, more: more)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(hex: HomeCard.fill), in: .rect(cornerRadius: 14, style: .continuous))
    }

    // MARK: - None: the day, as numbers

    private var quiet: some View {
        let day = HomeNow.day(board: store.board, today: store.today, focusedMinutes: focusedMinutes,
                              spentUSD: state.spentToday(now: now), lastFinished: state.lastFinished, now: now)
        return VStack(alignment: .leading, spacing: 6) {
            Text(HomeNow.quietLine(shipped: day.shipped))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(NotchInk.theme)
                .lineLimit(1)
            HStack(alignment: .top, spacing: 18) {
                figure("\(day.shipped)", "shipped")
                figure(BoardLogic.duration(minutes: day.focusedMinutes), "focused")
                figure(HomeNow.dollars(day.spentUSD), "spent")
            }
            .padding(.top, 2)
            Text(state.modInstalled ? (day.last ?? "Sessions show up here as they start.")
                 : "Install the Luna mod in Settings → Mod, and I'll watch Claude Code.")
                .font(.system(size: 10.5))
                .foregroundStyle(Color(hex: NotchRowMetrics.timeHex))
                .lineLimit(1)
        }
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.system(size: 18, weight: .bold)).monospacedDigit().foregroundStyle(NotchInk.primary)
            Text(label).font(.system(size: 10)).foregroundStyle(Color(hex: NotchRowMetrics.timeHex))
        }
    }

    // MARK: - One: the hero

    /// "3/7": which step the ticker shows, out of how many. Nothing for a
    /// session with one step or none.
    static func stepPosition(_ task: AgentTask) -> String? {
        let count = task.steps.count
        return count > 1 ? "\(min(task.stepIndex + 1, count))/\(count)" : nil
    }

    private func hero(_ task: AgentTask) -> some View {
        let board = store.board
        let ticket = HomeNow.ticket(forTask: task.id, board: board)
        let names = ticket.map { runs.recipe(for: $0).phases } ?? []
        let h = HomeNow.hero(task, ticket: ticket, board: board, phaseNames: names)
        let hex = Self.stateHex(task.state)
        return Button { open(task) } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(h.kicker).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(NotchInk.text(hex)).lineLimit(1)
                    Spacer(minLength: 4)
                    if let p = h.project { Text(p).font(.system(size: 10)).foregroundStyle(Color(hex: NotchRowMetrics.timeHex)).lineLimit(1) }
                }
                Text(h.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(NotchInk.primary).lineLimit(1)
                if let current = h.current, !h.phases.isEmpty {
                    PhaseStepper(names: h.phases, current: current, hex: hex)
                }
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    turnTime(task).font(.system(size: 17, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(NotchInk.primary)
                    if let c = task.context?.percent { meta("\(c)% context") }
                    if let cost = task.costUSD { meta(HomeNow.dollars(cost)) }
                    Spacer(minLength: 4)
                    if let step = h.step {
                        Text(step).font(.system(size: 10.5)).foregroundStyle(Color.white.opacity(0.6)).lineLimit(1).truncationMode(.middle)
                    }
                }
                .padding(.top, 2)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    /// The turn's time: the system's own timer while it works (no clock of
    /// ours ticking), else how long the last turn took.
    @ViewBuilder private func turnTime(_ task: AgentTask) -> some View {
        if let since = task.turnStartedAt, task.state.isProcessing {
            Text(timerInterval: since...Date.distantFuture, countsDown: false)
        } else if let s = task.lastTurnSeconds {
            Text(String(format: "%d:%02d", s / 60, s % 60))
        } else {
            Text("–")
        }
    }

    // MARK: - Several: small Live Activities

    private func list(_ rows: [AgentTask], more: Int) -> some View {
        let all = HomeNow.running(state.claudeSessions).count
        let phases = state.runPhases(board: store)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("SESSIONS · \(all)").font(.system(size: 10, weight: .bold)).tracking(0.6).foregroundStyle(Color.white.opacity(0.45))
                Spacer(minLength: 4)
                Button { state.open(.sessions) } label: {
                    Text(more > 0 ? "+\(more) · Sessions ›" : "Sessions ›").font(.system(size: 10)).foregroundStyle(Color(hex: NotchRowMetrics.timeHex))
                }
                .buttonStyle(.plain)
            }
            .padding(.bottom, 2)
            ForEach(rows) { row($0, phase: phases[$0.id]) }
        }
    }

    private func row(_ task: AgentTask, phase: CompactRung.Phase?) -> some View {
        let asking = task.state == .approval || task.state == .question
        let hex = Self.stateHex(task.state)
        return HStack(spacing: 7) {
            if asking { Circle().fill(Color(hex: hex)).frame(width: 8, height: 8) } else { StateGlyph(state: task.state, size: 12) }
            Text(task.name)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(NotchInk.primary)
                .lineLimit(1)
                .frame(maxWidth: 110, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            Text(task.steps.last ?? "")
                .font(.system(size: 11.5))
                .foregroundStyle(Color.white.opacity(0.5))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            tail(task, phase: phase)
        }
        .padding(.horizontal, 6)
        .frame(height: 22)
        .background(asking ? Color(hex: hex).opacity(0.12) : .clear, in: .rect(cornerRadius: 8))
        .padding(.horizontal, -6)
        .contentShape(.rect)
        .onTapGesture { open(task) }
    }

    @ViewBuilder private func tail(_ task: AgentTask, phase: CompactRung.Phase?) -> some View {
        switch task.state {
        case .approval:
            if let a = state.pendingApproval, HookServer.taskId(forSession: a.sessionId) == task.id {
                // Allow from the click only, through the one decision path.
                NotchRowButton("Allow", tone: .needsYou) { HookServer.shared.decide(.allow, for: a.id) }
            } else {
                NotchRowButton("Review") { open(task) }
            }
        case .question:
            NotchRowButton("Answer") { open(task) }
        case .working, .thinking, .searching:
            if let phase { PhaseDots(index: phase.index, total: phase.total) }
            if let since = task.turnStartedAt {
                Text(timerInterval: since...Date.distantFuture, countsDown: false)
                    .font(.system(size: 10.5)).monospacedDigit().foregroundStyle(Color(hex: NotchRowMetrics.timeHex))
                    .frame(maxWidth: 38, alignment: .trailing)
            }
        case .finished: meta("done")
        case .error: meta("error")
        case .ratelimit: meta("limited")
        default: meta(task.lastActivity.shortAgo(from: now, underAMinute: "now"))
        }
    }

    private func meta(_ text: String) -> some View {
        Text(text).font(.system(size: 10.5)).monospacedDigit().foregroundStyle(Color(hex: NotchRowMetrics.timeHex)).lineLimit(1)
    }

    /// A state's colour: working blue, waiting amber, asking cyan.
    nonisolated static func stateHex(_ s: BotState) -> String {
        switch s {
        case .thinking, .searching: BotState.working.hex
        default: s.hex
        }
    }

    /// A session opens in its own view; one waiting on an approval or a
    /// question opens the Inbox on its card.
    private func open(_ task: AgentTask) {
        state.setFocus(task.id)
        if task.state == .approval || task.state == .question,
           let e = deck.entries().first(where: { $0.kind.blocksAnAgent && $0.sessionId.map(HookServer.taskId(forSession:)) == task.id }) {
            deck.showInInbox(e)
        } else if let s = live.list.first(where: { $0.answers(to: task.id) }) {
            // This row's session, not one opened earlier: its view, or what it did.
            state.openSession(s)
        } else {
            state.openSessionId = task.id
            state.setView(.session)
        }
    }
}

/// A run's phases as named points (Zomato's, Wonder's stepper): those done
/// filled, the current one ringed, the rest grey, joined by a line.
struct PhaseStepper: View {
    let names: [String]
    /// 1-based.
    let current: Int
    let hex: String

    var body: some View {
        let ink = Color(hex: hex)
        let rest = Color.white.opacity(0.18)
        HStack(spacing: 0) {
            ForEach(Array(names.enumerated()), id: \.offset) { i, name in
                let n = i + 1
                Group {
                    if n == current {
                        Circle().fill(Color.black).frame(width: 11, height: 11).overlay(Circle().strokeBorder(ink, lineWidth: 2))
                    } else {
                        Circle().fill(n < current ? ink : rest).frame(width: 9, height: 9)
                    }
                }
                .help(name)
                .accessibilityLabel("\(name), \(n < current ? "done" : n == current ? "now" : "to come")")
                if n < names.count {
                    Rectangle().fill(n < current ? ink : rest).frame(height: 2).frame(maxWidth: .infinity)
                }
            }
        }
        .frame(height: 12)
    }
}

/// A row's phase dots, "3 of 5": one short bar a phase, those reached lit.
struct PhaseDots: View {
    let index: Int
    let total: Int
    /// One bar's length: Home's rows 9, the Sessions list's narrower 6.
    var width: CGFloat = 9

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<max(0, min(total, 9)), id: \.self) { i in
                Capsule().fill(i < index ? Color(hex: NotchInk.working) : Color.white.opacity(0.18)).frame(width: width, height: 3)
            }
        }
        .accessibilityLabel("phase \(index) of \(total)")
    }
}
