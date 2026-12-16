import SwiftUI
import BuddyEngine
import LunaDesign

/// A coordinator's part of its thread (Labs: Session tools), as
/// GxCoordinator draws it: the plan waiting for Start N threads, and each
/// thread's held approval or question relayed, the thread's own card on the
/// same `HookServer.decide` / `answerQuestion`. The coordinator never
/// answers for you.
struct CoordinatorCards: View {
    let session: AgentSession
    @Environment(AgentSessionStore.self) private var store
    @Environment(CoordinatorDesk.self) private var desk

    var body: some View {
        if session.leads, let proposal = desk.proposal(for: session.id) {
            CoordinatorPlanCard(proposal: proposal, starting: desk.starting.contains(session.id), canStart: desk.canStart)
        }
        let held = store.held
        ForEach(ThreadReports.relays(for: session.id, in: store.sessions)) { thread in
            RelayedCard(thread: thread, pending: AgentCards.pending(for: thread, approvals: held.approvals, questions: held.questions))
        }
    }
}

/// "Plan: 3 threads, each in its own worktree": the threads, Start N threads (your click) and Change the plan.
struct CoordinatorPlanCard: View {
    let proposal: CoordinatorDesk.Proposal
    let starting: Bool
    let canStart: Bool
    @Environment(CoordinatorDesk.self) private var desk
    @State private var failure: String?

    nonisolated static func startTitle(_ n: Int) -> String { "Start \(n) thread\(n == 1 ? "" : "s")" }
    nonisolated static func heading(_ n: Int) -> String { "Plan: \(n) thread\(n == 1 ? "" : "s"), each in its own worktree" }
    nonisolated static func line(_ spec: CoordinatorTools.ThreadSpec) -> String { "\(spec.engine.displayName) · \(spec.branch)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(Self.heading(proposal.threads.count), systemImage: "point.3.connected.trianglepath.dotted")
                .font(.system(size: 13, weight: .semibold))
            ForEach(Array(proposal.threads.enumerated()), id: \.offset) { i, spec in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(i + 1)").font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(spec.name).font(.system(size: 12.5, weight: .medium))
                        Text(Self.line(spec)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    }
                }
                .help(spec.prompt)
            }
            HStack(spacing: 6) {
                Button(Self.startTitle(proposal.threads.count)) {
                    failure = nil
                    Task {
                        do { try await desk.start(proposal.coordinator) } catch { failure = error.localizedDescription }
                    }
                }
                .buttonStyle(InspectorButtonStyle(tone: .primary))
                .disabled(starting || !canStart)
                Button("Change the plan") { desk.discard(proposal.coordinator) }
                    .buttonStyle(InspectorButtonStyle(tone: .grey))
                    .help("Puts the plan away: tell the coordinator what to change")
                Text(canStart ? "Nothing starts until you press it" : "Threads need Luna's direct build")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(.top, 2)
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(Color(hex: BotState.error.hex))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(WindowChrome.raised, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(hex: BotState.approval.hex).opacity(0.5)))
    }
}

/// A thread's own card in its coordinator's chat: "From HookServer release · asks you".
struct RelayedCard: View {
    let thread: AgentSession
    let pending: AgentCards
    @Environment(AgentSessionStore.self) private var store
    @Environment(BoardNavigator.self) private var navigator

    nonisolated static func head(_ thread: String) -> String { "From \(thread) · asks you" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(Self.head(thread.title)).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                Button("Open thread") { navigator.show(session: thread.id.uuidString) }
                    .buttonStyle(InspectorButtonStyle(tone: .plain))
            }
            switch pending {
            case .claudeApproval(let a):
                ApprovalCard(kind: a.tool == "Bash" ? .command : .fileChange, detail: a.command, reason: nil, preview: a.preview) { d in
                    store.decide(d, for: a.id)
                }
            case .claudeQuestion(let q):
                QuestionCard(question: q, onAnswer: { store.answerQuestion($0, for: q.id) })
            case .none:
                EmptyView()
            }
            Text("The thread's own card, relayed: the coordinator never answers for you.")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary)
        }
    }
}

/// "Thread report · Mod side · 10:41": what a thread said, as its coordinator's chat shows it.
struct ThreadReportCard: View {
    let report: ThreadReports.Parsed
    /// The thread, when it is still open: Open thread goes there.
    var thread: UUID?
    @Environment(BoardNavigator.self) private var navigator

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.turn.down.left").font(.system(size: 11)).foregroundStyle(.secondary)
                Text(ThreadReports.prefix + report.name + (report.time.isEmpty ? "" : " · " + report.time))
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                if let thread {
                    Button("Open thread") { navigator.show(session: thread.uuidString) }
                        .buttonStyle(InspectorButtonStyle(tone: .plain))
                }
            }
            MarkdownView(text: report.text, baseSize: 12.5, tint: .primary, lineSpacing: 2.5, codeFill: WindowChrome.hairline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(WindowChrome.raised, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(WindowChrome.hairline))
    }
}
