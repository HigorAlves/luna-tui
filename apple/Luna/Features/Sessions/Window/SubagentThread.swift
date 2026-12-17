import SwiftUI
import LunaDesign

/// One subagent's own conversation (Labs: Session tools, pin 24), in place of
/// the session's thread: ‹ back, its name and state, the job it was given,
/// then what it said and each tool it ran, as its frames brought them.
struct SubagentThread: View {
    let record: ToolRecord
    let agent: SubagentSnapshot
    let sessionTitle: String
    let onBack: () -> Void
    private var type: AgentTypography { .current }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    Label(sessionTitle, systemImage: "chevron.left").font(.system(size: 12)).lineLimit(1)
                }
                .buttonStyle(.plain).foregroundStyle(SettingsTheme.accent)
                .help("Back to the session")
                Divider().frame(height: 14)
                Image(systemName: "person.2").font(.system(size: 11)).foregroundStyle(SettingsTheme.accent)
                Text(agent.name.isEmpty ? "Subagent" : agent.name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                MentionPill(text: SubagentLane.stateWord(agent.status), tone: SubagentLane.tone(agent.status))
                Spacer(minLength: 6)
                Text(SubagentLane.meta(tools: agent.tools, duration: record.duration)).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20).frame(height: 40)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if !record.detail.isEmpty {
                        Text(record.detail).font(.system(size: type.small)).foregroundStyle(.secondary)
                            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                            .background(SettingsTheme.card, in: RoundedRectangle(cornerRadius: 8))
                            .textSelection(.enabled)
                    }
                    ForEach(Array(agent.lines.enumerated()), id: \.offset) { _, line in
                        switch line.kind {
                        case .tool:
                            Label(line.text, systemImage: "wrench.and.screwdriver")
                                .font(.system(size: type.small, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                        case .text:
                            MarkdownView(text: line.text, baseSize: type.body, tint: .primary, lineSpacing: type.lineSpacing,
                                         codeFill: Color.primary.opacity(0.07))
                                .textSelection(.enabled)
                        }
                    }
                    if agent.lines.isEmpty {
                        Text(agent.status == .running ? "Nothing said yet" : agent.lastText)
                            .font(.system(size: type.small)).foregroundStyle(.secondary)
                    } else if agent.status == .running, !agent.activity.isEmpty {
                        Label(agent.activity, systemImage: "arrow.right").font(.system(size: type.small)).foregroundStyle(InspectorInk.working)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: 640).frame(maxWidth: .infinity)
                .padding(.horizontal, 28).padding(.vertical, 18)
            }
            .defaultScrollAnchor(.bottom)
        }
    }
}
