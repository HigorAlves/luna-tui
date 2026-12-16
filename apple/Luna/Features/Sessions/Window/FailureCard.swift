import SwiftUI
import BuddyEngine
import LunaDesign

/// A failed turn in the thread (Labs: Session tools), as the thread study draws it: what
/// happened in plain words, when it is tried again and which try, and what helps: Try now,
/// Stop trying, Sign in again, Copy details.
struct FailureCard: View {
    @Environment(AgentSessionStore.self) private var sessionStore
    @Environment(IslandState.self) private var islandState
    let session: AgentSession
    let why: String

    nonisolated static func vendor(_ kind: AgentKind) -> String? {
        switch kind {
        case .claudeCode: "Anthropic"
        case .codex: "OpenAI"
        case .apple, .opencode: nil
        }
    }

    var body: some View {
        let kind = RunFailure.kind(why)
        let retry = session.retry
        let canRetry = RunFailure.canRetry(session.messages)
        let offers = RunFailure.offers(kind, trying: retry?.at != nil).filter { $0 != .tryNow || canRetry }
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.circle").font(.system(size: 15))
                .foregroundStyle(Color(hex: BotState.error.hex)).padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(RunFailure.title(kind, agent: session.kind.displayName, vendor: Self.vendor(session.kind)))
                    .font(.system(size: 13, weight: .semibold))
                line(kind, retry: retry, kept: canRetry && kind != .refused && kind != .other)
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    ForEach(offers, id: \.self) { button($0) }
                }
                .padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(WindowChrome.raised, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(hex: BotState.error.hex).opacity(0.3)))
        .help(why)
    }

    /// "Overloaded (529). Trying again in 8 sec, attempt 2 of 5. Your message is kept." The
    /// countdown is the system's relative date, so nothing of ours ticks.
    private func line(_ kind: RunFailure.Kind, retry: RunRetry?, kept: Bool) -> Text {
        let detail = RunFailure.detail(kind, text: why)
        let tail = kept ? " " + RunFailure.kept : ""
        if let retry, let at = retry.at {
            return Text("\(detail) Trying again in \(Text(at, style: .relative)), attempt \(retry.attempt) of \(RunFailure.delays.count).\(tail)")
        }
        return Text(verbatim: detail + tail)
    }

    @ViewBuilder private func button(_ offer: RunFailure.Offer) -> some View {
        let store = sessionStore
        switch offer {
        case .tryNow:
            Button("Try now") { Task { await store.retryNow(session.id) } }
                .buttonStyle(InspectorButtonStyle(tone: .primary))
        case .stopTrying:
            Button("Stop trying") { store.stopTrying(session.id) }
                .buttonStyle(InspectorButtonStyle(tone: .grey))
        case .signIn:
            Button("Sign in again") { islandState.openSettings(at: .agents) }
                .buttonStyle(InspectorButtonStyle(tone: .primary))
        case .copyDetails:
            Button("Copy details") { Pasteboard.copy(why) }
                .buttonStyle(InspectorButtonStyle(tone: .plain, ink: .secondary))
        }
    }
}
