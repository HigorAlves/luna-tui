import SwiftUI
import LunaDesign
import LunaMachine
import BuddyEngine

/// The Sessions tab (docs/design/island/island-redesign.html, "Sessions"; the
/// canvas's NotchSessions2 "The list"): every session, terminal and
/// Luna-run, in one list, waiting first, then working, each row a small
/// live update; the plan limits with the 5-hour forecast, and what it cost.
struct SessionsTabView: View {
    var state: IslandState
    @Environment(NotchSessionsLive.self) private var live

    /// The right card's width: the board's 290, narrowed to fit 780.
    static let limitsWidth: CGFloat = 246

    var body: some View {
        // Kept, not worked out here: a reply streaming elsewhere redraws nothing.
        let list = live.list
        HStack(spacing: 10) {
            SessionsCardSurface { sessions(list) }
            SessionsCardSurface { SessionsLimitsCard(state: state) }
                .frame(width: Self.limitsWidth)
        }
        .padding(.leading, IslandConst.contentLeading - IslandContentView.sideInset - 10)
        .padding(.trailing, 4)
        .padding(.top, 2).padding(.bottom, 4)
        // No scan here: `IslandState.open(_:)` asks for one on the way in.
    }

    // MARK: - Sessions

    @ViewBuilder private func sessions(_ all: [NotchSession]) -> some View {
        let (shown, more) = SessionsTab.visible(count: all.count)
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                SessionsLabel(all.isEmpty ? "SESSIONS" : "SESSIONS · \(all.count)")
                Spacer()
                Text(NotchSessions.counts(all)).font(.system(size: 10)).foregroundStyle(Color(hex: "#7E838A"))
            }
            .padding(.bottom, 3)
            if all.isEmpty {
                Text(state.modInstalled
                     ? "Nothing running. Start Claude Code in any terminal and it shows up here."
                     : "Install the Luna mod in Settings → Mod, then start Claude Code in any terminal.")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(NotchInk.theme)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
                Spacer(minLength: 0)
            } else {
                ForEach(all.prefix(shown)) { s in
                    SessionRow(session: s, open: { state.openSession(s) })
                }
                if more > 0 {
                    Text("+\(more) more").font(.system(size: 10.5)).foregroundStyle(NotchInk.tertiary).frame(height: 18)
                }
                Spacer(minLength: 0)
                Text("Click a session to open it, or drop a file on one.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color(hex: "#7E838A"))
            }
        }
    }
}

/// The two cards' ground: the island's #141418, 14 round.
struct SessionsCardSurface<Content: View>: View {
    @ViewBuilder let content: () -> Content

    static var fill: Color { Color(hex: "#141418") }

    var body: some View {
        content()
            .padding(.horizontal, 13).padding(.vertical, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Self.fill, in: .rect(cornerRadius: 14, style: .continuous))
    }
}

/// "SESSIONS · 4", "PLAN LIMITS": the cards' small caps.
struct SessionsLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 10, weight: .bold)).tracking(0.6).foregroundStyle(Color.white.opacity(0.45))
    }
}

/// One session as a small live update: its state, name, what it does now,
/// its branch or ticket, the harness's phases, the one chip worth watching,
/// and how long the turn has run. Waiting, the Inbox's one action in place;
/// done, what it did.
struct SessionRow: View {
    let session: NotchSession
    var deck: InboxDeck = .shared
    let open: () -> Void

    private var s: NotchSession { session }

    var body: some View {
        // Only a waiting row reads the Inbox: its entry is the row's action.
        let entry = s.waiting ? deck.entries().first { $0.sessionId != nil && $0.sessionId == s.agentSessionId } : nil
        HStack(spacing: 6) {
            Button(action: open) {
                HStack(spacing: 6) {
                    SessionStateMark(state: s.state, waiting: s.waiting)
                    Text(SessionsTab.cut(s.title, 17))
                        .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(NotchInk.primary)
                        .lineLimit(1).fixedSize()
                    Text(line(entry)).font(.system(size: 11.5)).foregroundStyle(Color.white.opacity(0.5)).lineLimit(1)
                        .frame(minWidth: 0, alignment: .leading).layoutPriority(1)
                    Spacer(minLength: 4)
                    if !s.waiting, !s.done {
                        if let tag = s.ticket ?? s.branch {
                            Text(SessionsTab.tag(tag)).font(.system(size: 10)).foregroundStyle(Color(hex: "#7E838A")).lineLimit(1).fixedSize()
                        }
                        if let p = s.phase { PhaseDots(index: p.index, total: p.total, width: 6) }
                        if let c = s.chip { SessionChip(text: NotchSessions.chipText(c, short: true), tone: NotchSessions.tone(c), small: true) }
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            tail(entry)
        }
        .padding(.horizontal, 8)
        .frame(height: 27)
        .background(s.waiting ? Color(hex: BotState.approval.hex).opacity(0.12) : .clear, in: .rect(cornerRadius: 9))
        .padding(.horizontal, -8)
    }

    /// What the row says after the name.
    private func line(_ entry: InboxQueue.Entry?) -> String {
        if s.waiting, let entry { return InboxQueue.line(entry) }
        if s.done { return SessionsDone.rowLine(s) }
        if s.terminal != nil, s.state == .idle { return "\(s.terminal!) · waiting for you" }
        return s.step
    }

    @ViewBuilder private func tail(_ entry: InboxQueue.Entry?) -> some View {
        if s.waiting, let entry, let b = NotchInboxRow.action(entry) {
            // The Inbox's own button: the same `InboxDeck.perform`, from the click.
            SessionChip(text: b.title + (b.style == .primary && entry.kind != .question ? " ↩" : ""), tone: .warn, filled: true) {
                NotchInboxRow.press(b, on: entry, deck: deck)
            }
        } else if s.done {
            SessionChip(text: "Summary", tone: .plain, hex: NotchInk.done) { open() }
        } else {
            SessionTurnTime(session: s).frame(width: 32, alignment: .trailing)
        }
    }
}

/// A row's state: a dot for what waits, rests or is done, the spinner while it works.
struct SessionStateMark: View {
    let state: BotState
    var waiting = false

    var body: some View {
        switch state {
        case .working, .thinking, .searching:
            GlyphSpinner(color: Color(hex: BotState.working.hex)).frame(width: 13, height: 13)
        default:
            Circle().fill(Color(hex: Self.hex(state))).frame(width: 8, height: 8).frame(width: 13, height: 13)
        }
    }

    nonisolated static func hex(_ state: BotState) -> String {
        switch state {
        case .approval: BotState.approval.hex
        case .question: BotState.question.hex
        case .finished: BotState.finished.hex
        case .error: BotState.error.hex
        case .ratelimit: BotState.ratelimit.hex
        default: "#A0A5AC"
        }
    }
}

/// How long the turn has run ("1:12"), or how long ago it last spoke.
struct SessionTurnTime: View {
    let session: NotchSession

    var body: some View {
        let style = Font.system(size: 10.5)
        Group {
            if session.working, let since = session.turnStartedAt {
                Text(timerInterval: since...Date.distantFuture, countsDown: false).monospacedDigit()
            } else {
                switch session.state {
                case .error: Text("error")
                case .ratelimit: Text("limited")
                default: Text(session.lastActivity.shortAgo(underAMinute: "now")).monospacedDigit()
                }
            }
        }
        .font(style).foregroundStyle(Color(hex: "#7E838A")).lineLimit(1)
    }
}

/// A small capsule: a row's cost or clock, a done row's Summary, a waiting
/// row's action. Amber from 80 %, red past it, plain on the faint tile.
struct SessionChip: View {
    let text: String
    var tone: BoardClocks.Clock.Tone = .plain
    /// A meaning's colour of its own, for Summary's green.
    var hex: String? = nil
    var filled = false
    var small = false
    var action: (() -> Void)? = nil

    private var colorHex: String? {
        if let hex { return hex }
        switch tone {
        case .plain: return nil
        case .warn: return BotState.approval.hex
        case .over: return BotState.error.hex
        }
    }

    var body: some View {
        let label = Text(text)
            .font(.system(size: small ? 10 : 10.5, weight: .semibold)).monospacedDigit().lineLimit(1)
            .foregroundStyle(filled ? Color.black : colorHex.map { NotchInk.text($0) } ?? Color.white.opacity(0.7))
            .padding(.horizontal, 7).frame(height: small ? 16 : 20)
            .background(filled ? Color(hex: colorHex ?? "#FFFFFF") : colorHex.map { Color(hex: $0).opacity(0.22) } ?? Color.white.opacity(0.08),
                        in: .capsule)
            .fixedSize()
        if let action {
            Button(action: action) { label }.buttonStyle(.plain)
        } else {
            label
        }
    }
}

/// The plan limits (Claude's 5 hours and week, Codex's 5 hours) with the
/// 5-hour forecast, and the spend: today against the day's budget, 14 days.
struct SessionsLimitsCard: View {
    var state: IslandState
    @Environment(NotchSessionsLive.self) private var live

    var body: some View {
        let rows = PlanLimitRows.rows(claude: state.rateLimits, codex: state.codexRateLimits, samples: state.limitSamples)
        let spend = SessionsSpend.summary(days: state.usageDays, now: Date())
        let budget = SessionsSpend.dayLimit(MachinePanes.budgets.day)
        VStack(alignment: .leading, spacing: 7) {
            SessionsLabel("PLAN LIMITS")
            if rows.isEmpty {
                Text("Claude Code reports them after a turn.")
                    .font(.system(size: 10.5)).foregroundStyle(Color(hex: "#7E838A"))
            }
            ForEach(rows) { row in LimitRowView(row: row) }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                Text("Today ").foregroundStyle(Color.white.opacity(0.65))
                Text(SessionsSpend.money(spend.today)).fontWeight(.semibold).foregroundStyle(.white)
                if let budget { Text(" of \(BoardBudget.money(budget))").foregroundStyle(Color.white.opacity(0.65)) }
                Spacer(minLength: 6)
                Text("14 d ").foregroundStyle(Color.white.opacity(0.65))
                Text(SessionsSpend.whole(spend.fourteenDays)).fontWeight(.semibold).foregroundStyle(.white)
            }
            .font(.system(size: 11)).monospacedDigit().lineLimit(1)
            SpendBars(bars: spend.bars, accent: NotchInk.theme).frame(height: 18)
        }
        .task { await MachinePanes.budgets.load() }
    }
}

/// One limit's row: its name and percentage, the meter with the hatched
/// forecast, and the warning line when today's pace runs it out first.
struct LimitRowView: View {
    let row: PlanLimitRows.Row

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(row.title).font(.system(size: 11)).foregroundStyle(Color(hex: "#D5D8DE"))
                Spacer(minLength: 4)
                Text(row.detail).font(.system(size: 10)).monospacedDigit().foregroundStyle(Color.white.opacity(0.55)).lineLimit(1)
            }
            ForecastMeter(percent: row.percent, projected: row.projected, hex: IslandStyle.meterHex(row.percent)).frame(height: 4)
            if let warning = row.warning {
                Text(warning).font(.system(size: 10.5)).foregroundStyle(NotchInk.text(BotState.approval.hex)).lineLimit(1)
            }
        }
    }
}

/// A limit's meter: what is used, then up to where the pace reaches at the
/// reset, hatched in the same colour.
struct ForecastMeter: View {
    let percent: Int
    let projected: Double?
    let hex: String

    var body: some View {
        Canvas { ctx, size in
            let track = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2)
            ctx.fill(track, with: .color(.white.opacity(0.12)))
            ctx.clip(to: track)
            let used = size.width * CGFloat(min(max(percent, 0), 100)) / 100
            if let projected, projected > Double(percent) {
                let end = size.width * CGFloat(min(projected, 100)) / 100
                var x = used
                while x < end {
                    ctx.fill(Path(CGRect(x: x, y: 0, width: min(3, end - x), height: size.height)),
                             with: .color(Color(hex: hex).opacity(0.45)))
                    x += 5
                }
            }
            ctx.fill(Path(CGRect(x: 0, y: 0, width: used, height: size.height)), with: .color(Color(hex: hex)))
        }
        .accessibilityLabel("\(percent)% used")
    }
}

/// The limit rows the card shows, in the board's order and words.
enum PlanLimitRows {
    struct Row: Identifiable, Equatable {
        let id: String
        let title: String
        let percent: Int
        let detail: String
        /// Where the hatched part ends, when today's pace says.
        let projected: Double?
        let warning: String?
    }

    /// Claude · 5 hours, Claude · week, Codex · 5 hours: three at most, Codex's
    /// week after them when room is left. A window past its reset is not
    /// drawn (Codex's are never measured again until a run); only the 5-hour
    /// window is forecast — an hour's pace says nothing of a week.
    nonisolated static func rows(claude: [RateLimitWindow], codex: [RateLimitWindow], samples: [String: [LimitForecast.Sample]],
                                 now: Date = Date(), calendar: Calendar = .current) -> [Row] {
        let format: (Date) -> String = { d in
            calendar.isDate(d, inSameDayAs: now) ? d.formatted(date: .omitted, time: .shortened)
                : d.formatted(.dateTime.weekday(.abbreviated))
        }
        func row(_ agent: String, _ w: RateLimitWindow) -> Row {
            let p = w.kind == "five_hour" ? LimitForecast.project(samples["\(agent).\(w.kind)"] ?? [], resetsAt: w.resetsAt, now: now) : nil
            return Row(id: "\(agent).\(w.kind)", title: title(agent, w),
                       percent: w.percentUsed,
                       detail: LimitForecast.detail(percent: w.percentUsed, projection: p, resetsAt: w.resetsAt, format: format),
                       projected: p?.percentAtReset,
                       warning: LimitForecast.warning(p, resetsAt: w.resetsAt, format: format))
        }
        let order = ["five_hour", "seven_day"]
        let live: (RateLimitWindow) -> Bool = { $0.resetsAt.map { $0 > now } ?? true }
        let c = order.compactMap { k in claude.first { $0.kind == k && live($0) } }.map { row("claude", $0) }
        let x = order.compactMap { k in codex.first { $0.kind == k && live($0) } }.map { row("codex", $0) }
        let firsts = c + x.prefix(1)
        return Array((firsts + x.dropFirst()).prefix(3))
    }

    nonisolated static func title(_ agent: String, _ w: RateLimitWindow) -> String {
        let who = agent == "codex" ? "Codex" : "Claude"
        switch w.kind {
        case "five_hour": return "\(who) · 5 hours"
        case "seven_day": return "\(who) · week"
        default: return "\(who) · \(PlanLimitText.label(w))"
        }
    }
}

/// How many session rows the tab shows: five fit; past that, four and a count.
enum SessionsTab {
    static let rows = 5

    /// A row's branch or ticket, cut to 12 characters: "LUNA-47", "fix/hook-st…".
    nonisolated static func tag(_ text: String) -> String { cut(text, 12) }

    /// `text` at most `n` characters, the last an ellipsis when it is cut.
    nonisolated static func cut(_ text: String, _ n: Int) -> String {
        text.count <= n ? text : String(text.prefix(n - 1)) + "…"
    }
    static func visible(count: Int) -> (shown: Int, more: Int) {
        count <= rows ? (count, 0) : (rows - 1, count - (rows - 1))
    }
}

extension SessionsCard.Layout {
    /// Waiting on you, then stopped, working, finished, idle; ties keep their order.
    static func sorted(_ sessions: [AgentTask]) -> [AgentTask] {
        sessions.enumerated()
            .sorted { (SessionsCard.rank($0.element.state), $0.offset) < (SessionsCard.rank($1.element.state), $1.offset) }
            .map(\.element)
    }
}

/// Fourteen days of estimated spend, one bar a day ending today.
enum SessionsSpend {
    /// The machine's day budget, as "of $X" says it; nil with none (no machine, or no limit set).
    static func dayLimit(_ day: MachineBudget?) -> Double? { day?.limitUsd.flatMap { $0 > 0 ? $0 : nil } }

    struct Summary: Equatable {
        let today: Double
        let fourteenDays: Double
        /// Oldest first; a day without usage is zero.
        let bars: [Double]
    }

    static let days = 14

    static func summary(days usage: [UsageDay], now: Date, calendar: Calendar = .current) -> Summary {
        let byDate = Dictionary(usage.map { ($0.date, UsageTracker.cost(of: $0)) }, uniquingKeysWith: +)
        let bars = (0..<days).reversed().map { back -> Double in
            let d = calendar.date(byAdding: .day, value: -back, to: now)!
            return byDate[UsageTracker.dayString(from: d, calendar: calendar)] ?? 0
        }
        return Summary(today: bars.last ?? 0, fourteenDays: bars.reduce(0, +), bars: bars)
    }

    static func money(_ v: Double) -> String {
        v >= 100 ? String(format: "$%.0f", v) : String(format: "$%.2f", v)
    }

    /// Whole dollars from ten up, "$61"; cents below.
    static func whole(_ v: Double) -> String {
        v >= 10 ? String(format: "$%.0f", v) : String(format: "$%.2f", v)
    }
}

/// A plan limit in words, with its reset on screen.
enum PlanLimitText {
    static func label(_ w: RateLimitWindow) -> String {
        switch w.kind {
        case "five_hour": "5-hour"
        case "seven_day": "Weekly"
        case "seven_day_opus": "Weekly Opus"
        case "seven_day_sonnet": "Weekly Sonnet"
        default: w.label
        }
    }

    static func detail(_ w: RateLimitWindow, now: Date, calendar: Calendar = .current) -> String {
        guard let at = w.resetsAt else { return "\(w.percentUsed)%" }
        let when = calendar.isDate(at, inSameDayAs: now)
            ? at.formatted(date: .omitted, time: .shortened)
            : at.formatted(.dateTime.weekday(.abbreviated))
        return "\(w.percentUsed)% · resets \(when)"
    }
}

/// One bar a day, in the buddy's colour: today full, the rest softer.
struct SpendBars: View {
    let bars: [Double]
    let accent: Color

    var body: some View {
        Canvas { ctx, size in
            guard !bars.isEmpty else { return }
            let gap: CGFloat = 3, top = max(bars.max() ?? 0, 0.0001)
            let w = max(1, (size.width - gap * CGFloat(bars.count - 1)) / CGFloat(bars.count))
            for (i, v) in bars.enumerated() {
                let x = CGFloat(i) * (w + gap)
                if v <= 0 {
                    ctx.fill(Path(CGRect(x: x, y: size.height - 1.5, width: w, height: 1.5)), with: .color(.white.opacity(0.12)))
                    continue
                }
                let h = max(2, CGFloat(v / top) * size.height)
                ctx.fill(Path(roundedRect: CGRect(x: x, y: size.height - h, width: w, height: h), cornerRadius: 1.5),
                         with: .color(accent.opacity(i == bars.count - 1 ? 1 : 0.45)))
            }
        }
        .accessibilityLabel("Spend over the last \(bars.count) days")
    }
}
