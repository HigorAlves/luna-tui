import SwiftUI
import BuddyEngine
import LunaDesign

/// It has gone quiet (Labs: Session tools), as GxAutomation draws it: how
/// long with no output, what it last ran, and three clicks: Ask where it is
/// (the nudge, steered in), Stop the turn, Keep waiting. Nothing is sent by itself.
struct StallCard: View {
    let session: AgentSession
    let quiet: StallWatch.Quiet
    var store: AgentSessionStore = .shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(StallWatch.title(since: quiet.since, now: Date())).font(.system(size: 13, weight: .semibold))
            if let last = quiet.last {
                Text(last).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Button("Ask where it is") { Task { await store.askWhereItIs(session.id) } }
                    .buttonStyle(InspectorButtonStyle(tone: .primary))
                Button("Stop the turn") { Task { await store.interrupt(session.id) } }
                    .buttonStyle(InspectorButtonStyle(tone: .grey))
                Button("Keep waiting") { store.keepWaiting(session.id) }
                    .buttonStyle(InspectorButtonStyle(tone: .grey))
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(WindowChrome.raised, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color(hex: BotState.approval.hex).opacity(0.5)))
    }
}
