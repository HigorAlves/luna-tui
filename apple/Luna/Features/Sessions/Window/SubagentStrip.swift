import SwiftUI
import LunaDesign
import BuddyEngine

/// The session's subagents summed above the composer (Labs: Session tools,
/// the Ghostex study's pin 24): "3 subagents · 2 running", then a chip for
/// each; a click opens that one's own conversation.
struct SubagentStrip: View {
    let agents: [(record: ToolRecord, agent: SubagentSnapshot)]
    let onOpen: (String) -> Void

    var body: some View {
        let running = agents.contains { $0.agent.status == .running }
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Circle().fill(Color(hex: (running ? BotState.working : BotState.finished).hex)).frame(width: 6, height: 6)
                    Text(Subagents.summary(agents.map(\.agent)) ?? "").font(.system(size: 11.5, weight: .semibold))
                }
                .padding(.horizontal, 9).frame(height: 24)
                .foregroundStyle(StatusPill.shade((running ? BotState.working : BotState.finished).hex))
                .background(Color(hex: (running ? BotState.working : BotState.finished).hex).opacity(0.16), in: Capsule())
                ForEach(agents, id: \.agent.id) { entry in
                    Button { onOpen(entry.agent.id) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "person.2").font(.system(size: 10))
                            Text(entry.agent.name.isEmpty ? "Subagent" : entry.agent.name).font(.system(size: 11.5)).lineLimit(1)
                            MentionPill(text: SubagentLane.stateWord(entry.agent.status), tone: SubagentLane.tone(entry.agent.status))
                        }
                        .padding(.horizontal, 9).frame(height: 24)
                        .background(SettingsTheme.card, in: Capsule())
                        .overlay(Capsule().strokeBorder(SettingsTheme.cardStroke))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Open its own conversation")
                }
            }
        }
    }
}
