import SwiftUI
import LunaDesign
import BuddyEngine

/// A terminal session's thread, read from what the mod and the transcript
/// already give the notch: no tool output (the mod does not forward it).
enum TerminalThread {
    /// The transcript's turns with this turn's steps after its last prompt.
    nonisolated static func lines(conversation: [ConversationMessage], steps: [String], turnStepStart: Int?) -> [AgentMessage] {
        func step(_ s: String) -> AgentMessage {
            AgentMessage(role: .tool, text: s, tool: ToolRecord(id: s, kind: .other, label: s, detail: s, finished: true))
        }
        let turnSteps = turnStepStart.map { Array(steps.dropFirst(min($0, steps.count))) } ?? steps
        var out: [AgentMessage] = []
        let lastUser = conversation.lastIndex { $0.role == .user }
        for (i, m) in conversation.enumerated() {
            out.append(AgentMessage(role: m.role == .user ? .user : .assistant, text: m.text))
            if i == lastUser { out += turnSteps.map(step) }
        }
        if lastUser == nil { out += turnSteps.map(step) }
        return out
    }
}

struct TerminalThreadView: View {
    @Environment(IslandState.self) private var islandState
    let taskId: String

    private var task: AgentTask? { islandState.tasks.first { $0.id == taskId } }
    private var sessionId: String { String(taskId.dropFirst("claude_".count)) }
    private var type: AgentTypography { .current }

    var body: some View {
        if let task {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    BuddyPreviewView(buddy: islandState.buddySettings.buddy, state: task.state).frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(task.steps.first ?? task.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        HStack(spacing: 4) {
                            Image(systemName: "terminal").font(.system(size: 10))
                            Text([task.name, task.model, task.permissionMode, task.context.map { "\($0.percent) % context" },
                                  task.costUSD.map { String(format: "$%.2f", $0) }].compactMap { $0 }.joined(separator: " · "))
                        }
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(task.state.rawValue.capitalized).font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color(hex: task.state.hex).opacity(0.18), in: Capsule())
                    Button("Open terminal", systemImage: "terminal") { TerminalOpener.open(for: task) }.controlSize(.small)
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                Divider()
                ScrollViewReader { scroller in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(TerminalThread.lines(conversation: islandState.conversations[sessionId] ?? [],
                                                     steps: task.steps, turnStepStart: task.turnStepStart)) { m in
                            switch m.role {
                            case .user:
                                // The block a mention adds after the words went to Claude, not to this thread.
                                Text(SessionMentions.words(m.text)).font(.system(size: type.body)).lineSpacing(type.lineSpacing).textSelection(.enabled).padding(10)
                                    .background(SettingsTheme.accentWash, in: RoundedRectangle(cornerRadius: 10))
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            case .assistant:
                                MarkdownView(text: m.text, baseSize: type.body, tint: .primary, lineSpacing: type.lineSpacing,
                                             codeFill: Color.primary.opacity(0.07))
                                    .textSelection(.enabled)
                            case .tool:
                                Label(m.text, systemImage: "wrench").font(.system(size: type.small)).foregroundStyle(.secondary)
                            case .thought, .marker:
                                EmptyView()   // a terminal's transcript lines carry neither
                            }
                        }
                        OutsideProposalCards(agentSession: sessionId)
                        Label("Seen through the mod: transcript and steps, no tool output", systemImage: "eye")
                            .font(.system(size: 11)).foregroundStyle(.tertiary)
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 24).padding(.vertical, 16)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
                .onAppear { DispatchQueue.main.async { scroller.scrollTo("end", anchor: .bottom) } }
                .onChange(of: islandState.conversations[sessionId]?.count) { _, _ in scroller.scrollTo("end", anchor: .bottom) }
                }
            }
        } else {
            ContentUnavailableView("Session ended", systemImage: "terminal")
        }
    }
}
