import SwiftUI
import LunaDesign
import BuddyEngine

/// One session, full height (docs/design/island/island-redesign.html, "One
/// session"; the canvas's NotchSessions2 "A session running" and "A session
/// waiting"): the header with ‹ › between sessions, the harness's stage line
/// as a thin live activity, the meta line with the pull request, the feed
/// with subagents under the call that started them, what is queued, and the
/// docked composer. While the session waits on you, the Inbox's card docks
/// where the composer was.
struct SessionDetailView: View {
    var state: IslandState
    @Environment(NotchSessionsLive.self) private var live

    var body: some View {
        // Kept, not worked out here: the list changes only when a row would.
        let list = live.list
        Group {
            if let s = NotchSessions.current(list, opened: state.openSessionId, focused: state.focusId) {
                SessionBody(state: state, session: s, list: list)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    SessionBackButton { state.setView(.claude) }
                    Text("No session. Start Claude Code in any terminal, or a session in Luna's window.")
                        .font(.system(size: 12)).foregroundStyle(NotchInk.tertiary)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.leading, IslandConst.contentLeading - IslandContentView.sideInset)
        .padding(.trailing, 8)
        .padding(.top, 2).padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// What the feed follows: the newest line itself.
    nonisolated static func newest(_ messages: [ConversationMessage]) -> String? {
        messages.last?.id
    }
}

/// The body for one session. It reads the kept list's row only: what
/// streams (the feed, the queue, the composer's state) is read by the child
/// showing it, from this session's own `NotchSessionsLive.Run`.
private struct SessionBody: View {
    var state: IslandState
    let session: NotchSession
    let list: [NotchSession]
    @State private var picking: SessionPick? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(NotchSessionsLive.self) private var live
    @Environment(InboxDeck.self) private var inbox

    private var box: NotchSessionsLive.Run? { session.lunaId.map { live.run($0) } }

    var body: some View {
        let entries = session.waiting ? inbox.entries() : []
        let waitingEntry = entries.first { $0.sessionId != nil && $0.sessionId == session.agentSessionId }
        let box = box
        VStack(alignment: .leading, spacing: 7) {
            NotchSessionHeader(state: state, session: session, list: list)
            if let phase = session.phase { SessionActivityLine(session: session, phase: phase) }
            SessionMetaLine(state: state, session: session)
            if let entry = waitingEntry {
                SessionFeedView(state: state, session: session, box: box, compact: true)
                    .frame(height: 64)
                let i = entries.firstIndex { $0.id == entry.id } ?? 0
                NotchInboxCard(entry: entry, place: .docked(note: "also in Inbox, \(NotchQueuePager.words(index: i, count: entries.count))"))
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(Color(hex: BotState.approval.hex).opacity(0.1), in: .rect(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color(hex: BotState.approval.hex).opacity(0.55), lineWidth: 1.5))
                    .transition(.opacity)
            } else {
                SessionFeedView(state: state, session: session, box: box, compact: false)
                    .frame(maxHeight: .infinity)
                if let box { SessionQueuedSlot(box: box) }
                if session.isLuna || SessionComposerBar.listens(session) {
                    SessionComposerBar(state: state, session: session, box: box, picking: $picking)
                } else {
                    SessionNotListening(session: session)
                }
            }
        }
        .animation(Motion.fade(reduceMotion), value: waitingEntry?.id)
        // The docked card's keys are the Inbox's, as in the queue (`InboxDeck.docked`).
        .onChange(of: waitingEntry?.id, initial: true) { _, id in inbox.docked(id) }
        .overlay(alignment: .bottomTrailing) {
            if let picking {
                SessionPickSlot(state: state, session: session, box: box, pick: picking) { self.picking = nil }
                    .padding(.bottom, 44)
                    .transition(.opacity.combined(with: .scale(scale: Motion.scale(0.97, reduceMotion), anchor: .bottomTrailing)))
            }
        }
        .animation(Motion.pop(reduceMotion), value: picking)
    }
}

/// A terminal session whose mod is not polling: nothing typed here would
/// reach it, so no composer and no chips — the terminal is where to type.
struct SessionNotListening: View {
    let session: NotchSession

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "terminal").font(.system(size: 10))
            Text(Self.words(session)).lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5))
        .padding(.horizontal, 9).frame(height: 36)
        .background(Color.white.opacity(0.05), in: .rect(cornerRadius: 11, style: .continuous))
    }

    nonisolated static func words(_ s: NotchSession) -> String {
        "Type in \(s.terminal ?? "the terminal"): this session's mod isn't listening to the notch"
    }
}

/// What is queued for the next turn, read from this session's own value.
private struct SessionQueuedSlot: View {
    let box: NotchSessionsLive.Run

    var body: some View {
        if let run = box.session, let queued = run.messages.first(where: { $0.waiting == .queued }) {
            SessionQueuedLine(run: run, message: queued)
        }
    }
}

/// The chip's list, with the session read where it is drawn.
private struct SessionPickSlot: View {
    var state: IslandState
    let session: NotchSession
    let box: NotchSessionsLive.Run?
    let pick: SessionPick
    let done: () -> Void

    var body: some View {
        SessionPickList(state: state, session: session, run: box?.session, pick: pick, done: done)
    }
}

/// "‹ Sessions".
struct SessionBackButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: "chevron.left").font(.system(size: 9.5, weight: .semibold))
                Text("Sessions")
            }
            .font(.system(size: 11.5)).foregroundStyle(Color.white.opacity(0.55)).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Back to all sessions")
    }
}

/// "‹ Sessions  title  ticket · project  ‹ 3 of 4 ›".
struct NotchSessionHeader: View {
    var state: IslandState
    let session: NotchSession
    let list: [NotchSession]
    var done = false

    var body: some View {
        HStack(spacing: 8) {
            SessionBackButton { state.setView(.claude) }
            if done {
                Text("DONE").font(.system(size: 10.5, weight: .bold)).foregroundStyle(NotchInk.text(NotchInk.done))
            }
            Text(session.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(NotchInk.primary).lineLimit(1)
            Text(Self.subtitle(session, done: done)).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.55)).lineLimit(1)
            Spacer(minLength: 6)
            if list.count > 1 {
                SessionPager(index: list.firstIndex { $0.id == session.id } ?? 0, count: list.count) { delta in
                    if let next = NotchSessions.step(from: session.id, by: delta, in: list) { state.openSession(next) }
                }
            }
        }
    }

    /// "LUNA-47 · luna-notch", "luna-notch · fix/hook-state · Ghostty"; done, "main · 4 m ago".
    nonisolated static func subtitle(_ s: NotchSession, done: Bool, now: Date = Date()) -> String {
        if done { return [s.branch ?? s.project, s.lastActivity.shortAgo(underAMinute: "now") + " ago"].joined(separator: " · ") }
        if let ticket = s.ticket { return "\(ticket) · \(s.project)" }
        return [s.project == s.title ? nil : s.project, s.branch, s.terminal].compactMap { $0 }.joined(separator: " · ")
    }
}

/// "‹ 3 of 4 ›": the chevrons step round the list without going back.
struct SessionPager: View {
    let index: Int
    let count: Int
    let step: (Int) -> Void

    var body: some View {
        HStack(spacing: 4) {
            arrow("chevron.left", -1)
            Text(NotchQueuePager.words(index: index, count: count)).monospacedDigit()
            arrow("chevron.right", 1)
        }
        .font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.55))
    }

    private func arrow(_ symbol: String, _ delta: Int) -> some View {
        Button { step(delta) } label: {
            Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold)).frame(width: 14, height: 16).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(delta < 0 ? "The session before" : "The next session")
    }
}

/// The Home hero made thin: the stage line, the phases as a track, then the
/// stage clock and the spend against the ticket's budget.
struct SessionActivityLine: View {
    let session: NotchSession
    let phase: NotchSession.Phase

    var body: some View {
        HStack(spacing: 10) {
            Text(Self.stage(phase)).font(.system(size: 10.5, weight: .semibold)).tracking(0.3)
                .foregroundStyle(NotchInk.text(BotState.working.hex)).lineLimit(1).fixedSize()
            PhaseTrack(index: phase.index, total: phase.total)
            if let c = session.clock { SessionChip(text: NotchSessions.chipText(c, short: false), tone: NotchSessions.tone(c)) }
            if let c = session.spend { SessionChip(text: NotchSessions.chipText(c, short: false), tone: NotchSessions.tone(c)) }
        }
    }

    /// "IMPLEMENTING · 1 of 5".
    nonisolated static func stage(_ p: NotchSession.Phase) -> String {
        let of = "\(p.index) of \(p.total)"
        guard let name = p.name, !name.isEmpty else { return "PHASE · \(of)" }
        return "\(name.uppercased()) · \(of)"
    }
}

/// The phases as stops on a line: the one under way ringed in working blue.
struct PhaseTrack: View {
    let index: Int
    let total: Int

    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<max(total, 1), id: \.self) { i in
                if i > 0 { Rectangle().fill(Color.white.opacity(i < index ? 0.4 : 0.18)).frame(height: 2) }
                if i + 1 == index {
                    Circle().fill(Color.black).frame(width: 9, height: 9)
                        .overlay(Circle().strokeBorder(Color(hex: BotState.working.hex), lineWidth: 2))
                } else {
                    Circle().fill(i + 1 < index ? Color(hex: BotState.working.hex) : Color.white.opacity(0.18)).frame(width: 8, height: 8)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityLabel("Phase \(index) of \(total)")
    }
}

/// "Opus 5.5 · High · Standard", the context meter, the cost, and the pull
/// request with "Ask to fix" when its checks fail.
struct SessionMetaLine: View {
    var state: IslandState
    let session: NotchSession
    @Environment(SessionGitContext.self) private var gitContext
    @Environment(IslandDrafts.self) private var drafts

    var body: some View {
        HStack(spacing: 10) {
            let words = [session.model, session.effort, session.mode].compactMap { $0 }
            if !words.isEmpty { Text(words.joined(separator: " · ")).lineLimit(1) }
            if let ctx = session.context {
                HStack(spacing: 5) {
                    Capsule().fill(Color.white.opacity(0.12)).frame(width: 50, height: 4)
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color(hex: IslandStyle.meterHex(ctx.percent)))
                                .frame(width: max(2, 50 * CGFloat(min(ctx.percent, 100)) / 100), height: 4)
                        }
                    Text("\(ctx.percent)% context").monospacedDigit()
                }
                .help("\(ctx.tokens.formatted()) of \(ctx.window.formatted()) tokens")
            }
            if let cost = session.costUSD { Text(String(format: "$%.2f", cost)).monospacedDigit() }
            Spacer(minLength: 6)
            if let sid = session.agentSessionId, let pr = gitContext.pullRequest(forSession: sid) {
                SessionPullRequestPill(pr: pr)
                if pr.checks == .failing {
                    Button {
                        // The job goes in the composer, as the inspector's Fix the check: ↩ sends it.
                        drafts.setMessage(GitHubActivity.fixChecksPrompt(for: pr), to: SessionComposerBar.draftKey(session))
                    } label: { Text("Ask to fix").foregroundStyle(NotchInk.theme) }
                    .buttonStyle(.plain)
                    .help("Put a prompt to fix the failing checks in the composer; it goes when you press Return")
                }
            }
        }
        .font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.6))
    }
}

/// "PR #29 · checks failing", in its state's colour.
struct SessionPullRequestPill: View {
    let pr: GitHubPullRequest

    var body: some View {
        let hex = Self.hex(pr)
        Button { NSWorkspace.shared.open(pr.url) } label: {
            HStack(spacing: 5) {
                Circle().fill(Color(hex: hex)).frame(width: 6, height: 6)
                Text(verbatim: "PR #\(pr.number) · \(Self.state(pr))").lineLimit(1)
            }
            .font(.system(size: 11)).foregroundStyle(NotchInk.text(hex))
            .padding(.horizontal, 8).padding(.vertical, 1)
            .background(Color(hex: hex).opacity(0.2), in: .capsule)
        }
        .buttonStyle(.plain)
        .help("Open \(pr.title) on GitHub")
    }

    nonisolated static func hex(_ pr: GitHubPullRequest) -> String {
        if pr.hasConflicts || pr.checks == .failing { return BotState.error.hex }
        if pr.checks == .running { return BotState.approval.hex }
        return BotState.finished.hex
    }

    nonisolated static func state(_ pr: GitHubPullRequest) -> String {
        if pr.hasConflicts { return "conflicts" }
        switch pr.checks {
        case .failing: return "checks failing"
        case .running: return "checks running"
        default: break
        }
        if pr.isReadyToMerge { return "ready to merge" }
        switch pr.review {
        case .approved: return "approved"
        case .changesRequested: return "changes requested"
        case .required: return "review required"
        case .none: return pr.checks == .passing ? "checks passing" : "open"
        }
    }
}

/// "1 queued for the next turn: "…"  Steer now · Cancel" — the window's own
/// queue (`AgentSessionStore.steerNow`), and Cancel takes it back.
struct SessionQueuedLine: View {
    let run: AgentSession
    let message: AgentMessage
    @Environment(AgentSessionStore.self) private var store

    var body: some View {
        let count = run.messages.filter { $0.waiting == .queued }.count
        HStack(spacing: 6) {
            Image(systemName: "clock").font(.system(size: 10))
            Text("\(count) queued for the next turn: “\(SessionFeed.firstLine(message.text))”").lineLimit(1)
            if AgentThreadView.canSteerNow(waiting: message.waiting, status: run.status) {
                Button("Steer now") { Task { await store.steerNow(message.id, in: run.id) } }
                    .buttonStyle(.plain).foregroundStyle(NotchInk.theme)
                    .help("Send it into the turn under way instead of waiting for the next")
            }
            Button("· Cancel") { store.cancelQueued(message.id, in: run.id) }
                .buttonStyle(.plain).foregroundStyle(Color.white.opacity(0.45))
            Spacer(minLength: 0)
        }
        .font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.6))
    }
}

// MARK: - The feed

/// The live feed: the user's words quoted, tool calls as quiet lines with
/// their counts, subagents indented under their call, the agent's words.
struct SessionFeedView: View {
    var state: IslandState
    let session: NotchSession
    /// A Luna run's own value; nil for a terminal session.
    let box: NotchSessionsLive.Run?
    let compact: Bool
    var reader: ConversationReader = .shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.sessionFeedStill) private var still

    /// The lines kept: a waiting session's last few, else as many as the
    /// transcript reader holds (`ConversationReader.maxMessages`).
    private var lines: [SessionFeed.Line] {
        let limit = compact ? 3 : ConversationReader.maxMessages
        if let box { return SessionFeed.lines(box.session?.messages ?? [], limit: limit, counts: box.counts) }
        let sid = session.agentSessionId ?? ""
        let task = state.tasks.first { $0.id == session.id }
        return SessionFeed.lines(conversation: state.conversations[sid] ?? [], steps: Array((task?.turnSteps ?? []).suffix(4)),
                                 running: session.working, limit: limit)
    }

    /// The feed's foot: what following the newest line scrolls to.
    private static let foot = "feed-foot"

    var body: some View {
        let shown = lines
        Group {
            if still {
                // ImageRenderer draws no scroll view's content: a snapshot
                // gets the tail, the newest on the bottom edge.
                FeedTail(spacing: 5) { content(shown) }
            } else {
                // Read like a terminal: it follows the newest line, and
                // scrolls back through what the transcript reader holds.
                ScrollViewReader { scroller in
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 5) {
                            content(shown)
                            Color.clear.frame(height: 0).id(Self.foot)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .defaultScrollAnchor(.bottom)
                    .onChange(of: shown.last?.id) { _, _ in
                        withAnimation(Motion.follow(reduceMotion)) { scroller.scrollTo(Self.foot, anchor: .bottom) }
                    }
                    .onAppear { scroller.scrollTo(Self.foot, anchor: .bottom) }
                }
            }
        }
        .onAppear {
            if box == nil, let sid = session.agentSessionId, let path = state.tasks.first(where: { $0.id == session.id })?.transcriptPath {
                reader.refresh(sessionId: sid, transcriptPath: path)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, compact ? 8 : 9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
        .background(SessionsCardSurface<EmptyView>.fill, in: .rect(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder private func content(_ shown: [SessionFeed.Line]) -> some View {
        if shown.isEmpty {
            Text("Waiting for the first message in this session.").font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.35))
        }
        ForEach(shown) { SessionFeedLine(line: $0) }
        if session.working, box == nil, let since = session.turnStartedAt {
            HStack(spacing: 6) {
                Text("Turn").foregroundStyle(Color.white.opacity(0.4))
                Text(timerInterval: since...Date.distantFuture, countsDown: false).monospacedDigit()
            }
            .font(.system(size: 10.5)).foregroundStyle(NotchInk.text(BotState.working.hex))
        }
    }
}

extension EnvironmentValues {
    /// Drawn for a snapshot: the feed draws its tail still, as ImageRenderer
    /// draws no scroll view's content.
    @Entry var sessionFeedStill = false
}

/// Lines top-down; when they overflow, the stack slides up so the newest
/// sits on the bottom edge and the oldest are cut at the top.
struct FeedTail: Layout {
    var spacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        let total = heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1))
        return CGSize(width: width, height: proposal.height.map { min($0, total) } ?? total)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height }
        let total = heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1))
        var y = bounds.minY - max(0, total - bounds.height)
        for (view, h) in zip(subviews, heights) {
            view.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: h))
            y += h + spacing
        }
    }
}

/// One line of the feed.
struct SessionFeedLine: View {
    let line: SessionFeed.Line

    var body: some View {
        switch line.kind {
        case .prompt:
            Text(line.text).font(.system(size: 11.5)).foregroundStyle(Color.white.opacity(0.5)).lineLimit(1)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(NotchInk.theme.opacity(0.5)).frame(width: 2) }
        case .reply:
            Text(line.text).font(.system(size: 11.5)).foregroundStyle(NotchInk.primary).lineLimit(2)
        case .tool(let mark, let added, let removed, let meta):
            row(mark, text: line.text, added: added, removed: removed, meta: meta)
        case .subagent(let mark, let meta):
            row(mark, text: line.text, added: 0, removed: 0, meta: meta).padding(.leading, 18)
        }
    }

    private func row(_ mark: SessionFeed.Line.Mark, text: String, added: Int, removed: Int, meta: String) -> some View {
        HStack(spacing: 6) {
            SessionFeedMark(mark: mark)
            Text(text).lineLimit(1).foregroundStyle(mark == .running ? NotchInk.text(BotState.working.hex) : Color.white.opacity(0.55))
            if added + removed > 0 {
                Text("+\(added)").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Color(hex: "#6EE7A8"))
                Text("−\(removed)").font(.system(size: 10.5, design: .monospaced)).foregroundStyle(Color(hex: "#FF9C97"))
            }
            if !meta.isEmpty { Text("· \(meta)").foregroundStyle(Color.white.opacity(0.4)).lineLimit(1) }
        }
        .font(.system(size: 11.5))
    }
}

/// ✓, ✗, or the spinner (Core Animation's, `LoopLayer`).
struct SessionFeedMark: View {
    let mark: SessionFeed.Line.Mark

    var body: some View {
        switch mark {
        case .running: GlyphSpinner(color: Color(hex: BotState.working.hex)).frame(width: 11, height: 11)
        case .done: Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Color(hex: "#6EE7A8")).frame(width: 11)
        case .failed: Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Color(hex: "#FF9C97")).frame(width: 11)
        }
    }
}
