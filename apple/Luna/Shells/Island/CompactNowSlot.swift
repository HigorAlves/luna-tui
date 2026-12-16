import SwiftUI
import LunaDesign
import BuddyEngine

/// The closed island's right ear: the one rung `CompactRung` picked, drawn
/// as one glyph and one number coloured by meaning
/// (docs/design/island/island-redesign.html, "Closed"). Focus is not drawn here:
/// its timer has the bubble beside the island (`FocusBubbleView`).
struct CompactNowSlot: View {
    let rung: CompactRung

    /// The words beside the glyph. Nil for nothing to say, and for one
    /// session working, whose time is a live timer (`workingPrefix` leads it).
    nonisolated static func label(for rung: CompactRung) -> String? {
        switch rung {
        case .needsYou(let count, _): "\(count)"
        case .error: "Error"
        case .limited(let at): at.map { $0.formatted(date: .omitted, time: .shortened) } ?? "Limit"
        case .working(_, let count, _): count > 1 ? "\(count)" : nil
        case .meeting(let minutes, _): minutes == 0 ? "Now" : "\(minutes) m"
        case .timebox(_, let left, _): "\(left) m"
        case .done: "Done"
        case .nearLimit(let p): "\(p)%"
        case .parked(let count): "\(count)"
        case .rest(.planUsage(let p)): "\(p)%"
        case .rest(.nextEvent(let at)): at.formatted(date: .omitted, time: .shortened)
        case .rest(.nothing): nil
        }
    }

    /// One session working: its phase before its turn's time, "3/5 · ".
    nonisolated static func workingPrefix(_ phase: CompactRung.Phase?) -> String? {
        phase.map { "\($0.index)/\($0.total) · " }
    }

    /// The colour the rung's number and glyph take: its meaning's, lightened for text.
    nonisolated static func inkHex(for rung: CompactRung) -> String {
        switch rung {
        case .needsYou(_, let lit): NotchInk.textHex(lit ? NotchInk.alarm : NotchInk.needsYou)
        case .error: NotchInk.textHex(BotState.error.hex)
        case .limited: NotchInk.textHex(BotState.ratelimit.hex)
        case .working: NotchInk.textHex(NotchInk.working)
        case .meeting(_, let hex): NotchInk.textHex(hex ?? NotchInk.calendar)
        case .done: NotchInk.textHex(NotchInk.done)
        case .timebox, .nearLimit: "#F1F2F4"
        case .parked, .rest: IslandStyle.quietHex
        }
    }

    var body: some View {
        let ink = rung.isTimebox ? NotchInk.theme : Color(hex: Self.inkHex(for: rung))
        HStack(spacing: 5) {
            glyph
            if case .working(let since, 1, let phase) = rung {
                HStack(spacing: 0) {
                    if let prefix = Self.workingPrefix(phase) { Text(prefix).font(Self.font).monospacedDigit().foregroundStyle(ink) }
                    if let since {
                        // The system's own timer: no clock of ours ticking in the island.
                        Text(timerInterval: since...Date.distantFuture, countsDown: false)
                            .font(Self.font).monospacedDigit().foregroundStyle(ink)
                            .frame(maxWidth: 40, alignment: .leading)
                    }
                }
            } else if let text = Self.label(for: rung) {
                Text(text).font(Self.font).monospacedDigit().foregroundStyle(ink)
                    .contentTransition(.numericText())
            }
            if case .timebox(_, _, let progress) = rung { ThinBar(progress: progress, color: ink) }
        }
        .fixedSize()
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }

    static let font = Font.system(size: 12, weight: .bold, design: .rounded)

    @ViewBuilder private var glyph: some View {
        let ink = Color(hex: Self.inkHex(for: rung))
        switch rung {
        case .needsYou:
            Image(systemName: "tray.fill").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(ink)
        case .error:
            GlyphDisc(color: BotState.error.hex) { Image(systemName: "xmark").font(.system(size: 7, weight: .black)) }
        case .limited:
            GlyphDisc(color: BotState.ratelimit.hex) { Image(systemName: "hourglass").font(.system(size: 7.5, weight: .bold)) }
        case .working:
            GlyphSpinner(color: Color(hex: BotState.working.hex)).frame(width: 12, height: 12)
        case .meeting:
            Image(systemName: "calendar").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(ink)
        case .timebox:
            EmptyView()
        case .done:
            GlyphDisc(color: BotState.finished.hex) { Image(systemName: "checkmark").font(.system(size: 7, weight: .black)) }
        case .nearLimit(let p), .rest(.planUsage(let p)):
            SlotMeter(percent: p)
        case .rest(.nextEvent):
            Image(systemName: "calendar").font(.system(size: 10)).foregroundStyle(Color(hex: IslandStyle.quietHex))
        case .parked:
            // Windows kept in the notch: the Dock's own glyph for a window put away.
            Image(systemName: "dock.arrow.down.rectangle").font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Color(hex: IslandStyle.quietHex))
        case .rest(.nothing):
            EmptyView()
        }
    }
}

private extension CompactRung {
    var isTimebox: Bool { if case .timebox = self { true } else { false } }
}

/// A timebox's thin bar: how far through its block it is.
private struct ThinBar: View {
    let progress: Double
    let color: Color
    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.18))
            Capsule().fill(color).frame(width: 34 * CGFloat(min(max(progress, 0), 1)))
        }
        .frame(width: 34, height: 3)
    }
}

/// A small meter on the island's one scale.
private struct SlotMeter: View {
    let percent: Int
    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.12))
            Capsule().fill(Color(hex: IslandStyle.meterHex(percent)))
                .frame(width: 18 * CGFloat(min(max(percent, 0), 100)) / 100)
        }
        .frame(width: 18, height: 4)
    }
}

/// What the rung reads besides the island's own state: the focus, the timer, the board and the
/// chats' lines. The defaults are the app's; a root's view hands in what it reads from the environment.
@MainActor
struct RungSources {
    var focus: FocusSession = .shared
    var engine: PomodoroEngine = .shared
    var board: BoardStore = .shared
    var slackSay: SlackSay = .shared
    var teamsSay: TeamsSay = .shared
    var slack: SlackInbox = .shared
    var teams: TeamsInbox = .shared
    var inboxSay: InboxSay = .shared
}

extension IslandState {
    /// Everything the closed island's rung reads, at `now`, with `parked`
    /// windows in the notch.
    func compactRungInputs(focusRunning: Bool, parked: Int = 0, now: Date, from sources: RungSources = RungSources()) -> CompactRung.Inputs {
        CompactRung.Inputs(sessions: claudeSessions,
                           needsYou: needsYou(),
                           focusRunning: focusRunning,
                           quietFocus: sources.focus.holdsRequests,
                           letThrough: letThroughLines(from: sources),
                           events: calendarEvents,
                           unseenFinished: unseenFinished,
                           fiveHour: rateLimits.first { $0.kind == "five_hour" },
                           usedUp: rateLimits.first { $0.percentUsed >= 100 },
                           rest: restItem,
                           parked: parked,
                           timebox: planNow,
                           phases: runPhases(board: sources.board),
                           now: now)
    }

    /// Slack's and Teams' lines let through this focus, still open.
    func letThroughLines(from sources: RungSources = RungSources()) -> Int {
        let focus = sources.engine.focusID
        let slack = sources.slackSay, teams = sources.teamsSay
        var n = 0
        if let s = slack.said, CompactRung.stillLetThrough(saidInFocus: slack.saidInFocus, focusID: focus,
                                                          open: sources.slack.item(s.itemId)?.doneAt == nil) { n += 1 }
        if let t = teams.said, CompactRung.stillLetThrough(saidInFocus: teams.saidInFocus, focusID: focus,
                                                          open: sources.teams.item(t.itemId)?.doneAt == nil) { n += 1 }
        if sources.inboxSay.letThrough(focusID: focus) { n += 1 }
        return n
    }

    /// Each Luna-run session's phase, from its ticket's latest run, by the
    /// island's task id: the board knows what its harness last reported.
    func runPhases(board: BoardStore = .shared) -> [String: CompactRung.Phase] {
        var out: [String: CompactRung.Phase] = [:]
        for task in board.board.tasks where !task.isDone {
            guard let run = task.runs.last, run.endedAt == nil, let sid = run.agentSessionId,
                  let index = run.phaseIndex, let total = run.totalPhases, total > 0 else { continue }
            out["claude_\(sid)"] = CompactRung.Phase(index: index, total: total)
        }
        return out
    }
}
