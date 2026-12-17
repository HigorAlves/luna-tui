import SwiftUI
import LunaDesign

/// A session whose turn is done (NotchSessions2 "A session finished"): what
/// it did in four numbers — files with their counts, tests passed when a
/// test command ran, the time it worked, what it spent — the agent's last
/// line, then the next step: Open PR when it opened one, Review changes (the
/// window's diff) when it changed files and opened none, Follow up (the
/// composer), Dismiss. Only what the session already reports.
struct SessionDoneView: View {
    var state: IslandState
    @Environment(NotchSessionsLive.self) private var live
    @Environment(BoardNavigator.self) private var navigator

    var body: some View {
        let list = live.list
        Group {
            if let s = NotchSessions.current(list, opened: state.openSessionId, focused: state.focusId) {
                body(s, list: list)
            } else {
                SessionBackButton { state.setView(.claude) }
            }
        }
        .padding(.leading, IslandConst.contentLeading - IslandContentView.sideInset)
        .padding(.trailing, 8)
        .padding(.top, 2).padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func body(_ s: NotchSession, list: [NotchSession]) -> some View {
        let f = SessionsDone.finish(s, state: state)
        let pr = SessionsDone.pullRequestLink(s)
        return VStack(alignment: .leading, spacing: 8) {
            NotchSessionHeader(state: state, session: s, list: list, done: true)
            HStack(alignment: .top, spacing: 22) {
                if f.files > 0 {
                    figure("\(f.files) file\(f.files == 1 ? "" : "s")") {
                        HStack(spacing: 4) {
                            Text("+\(f.added)").foregroundStyle(Color(hex: "#6EE7A8"))
                            Text("−\(f.removed)").foregroundStyle(Color(hex: "#FF9C97"))
                        }
                        .font(.system(size: 10.5, design: .monospaced))
                    }
                }
                if let n = f.testsPassed {
                    figure("\(n) ✓", color: Color(hex: "#6EE7A8")) { caption("tests passed") }
                }
                if let w = f.worked { figure(SessionFeed.worked(w)) { caption("worked") } }
                if let spent = f.spent { figure(String(format: "$%.2f", spent)) { caption("spent") } }
            }
            if let last = f.lastLine, !last.isEmpty {
                Text("“\(last)”").font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.8)).lineLimit(2)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if let pr {
                    NotchButton(String("Open PR #\(pr.number)"), kind: .primary, opensWindow: true) { NSWorkspace.shared.open(pr.url) }
                }
                if f.files > 0, pr == nil {
                    NotchButton("Review changes", kind: .primary, opensWindow: true) {
                        navigator.show(session: SessionsDone.windowId(s))
                    }
                }
                NotchButton("Follow up", kind: pr == nil && f.files == 0 ? .primary : .secondary) {
                    state.openSessionId = s.id
                    state.setView(.session)
                }
                Spacer(minLength: 0)
                Button("Dismiss") {
                    state.dismissedDone = NotchSessions.dismissing(s, in: state.dismissedDone, listed: list)
                    state.setView(.claude)
                }
                .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.5))
                .help("Put it away until its next turn")
            }
        }
    }

    private func figure<Under: View>(_ value: String, color: Color = NotchInk.primary, @ViewBuilder under: () -> Under) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.system(size: 18, weight: .bold)).monospacedDigit().foregroundStyle(color).lineLimit(1)
            under()
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 10.5)).foregroundStyle(Color(hex: "#7E838A"))
    }
}

/// What a done session did, from what it already reports.
@MainActor
enum SessionsDone {
    /// The live list's numbers for the turn (`NotchSessionsLive`, once per
    /// turn); worked out here only for a session handed in by hand.
    static func finish(_ s: NotchSession, state: IslandState, store: AgentSessionStore = .shared) -> SessionFeed.Finish {
        if let f = s.finish { return f }
        if let id = s.lunaId, let run = store.sessions.first(where: { $0.id == id }) {
            return SessionFeed.finish(run.messages, turn: run.lastTurn, cost: run.costUSD)
        }
        return NotchSessions.finish(task: state.tasks.first { $0.id == s.id }, conversation: state.conversations[s.agentSessionId ?? ""])
    }

    /// The pull request the session opened, or its branch's.
    static func pullRequest(_ s: NotchSession, context: SessionGitContext = .shared) -> GitHubPullRequest? {
        s.agentSessionId.flatMap { context.pullRequest(forSession: $0) }
    }

    /// The pull request to open: its branch's on GitHub, else the one the session opened or linked.
    static func pullRequestLink(_ s: NotchSession) -> (number: Int, url: URL)? {
        if let pr = pullRequest(s) { return (pr.number, pr.url) }
        guard let url = s.linkedPullRequest, let n = Int(url.lastPathComponent) else { return nil }
        return (n, url)
    }

    /// A PR's number the session linked or opened itself, when git has none.
    static func linkedNumber(_ s: NotchSession) -> Int? {
        s.linkedPullRequest.flatMap { Int($0.lastPathComponent) }
    }

    /// The row's line: "Done · PR #28 · +45 −12".
    static func rowLine(_ s: NotchSession) -> String {
        let f = finish(s, state: .shared)
        return NotchSessions.doneLine(pr: pullRequest(s)?.number ?? linkedNumber(s), added: f.added, removed: f.removed, last: f.lastLine)
    }

    /// What Luna's window opens it by: its own id, or a terminal's `claude_<id>`.
    static func windowId(_ s: NotchSession) -> String {
        s.lunaId?.uuidString ?? s.id
    }
}
