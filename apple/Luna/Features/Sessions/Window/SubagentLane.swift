import SwiftUI
import LunaDesign

/// A subagent as a lane under its `Agent` call (docs/notch/SESSION-ROADMAP.md
/// §2.6): its name and state as the study's pill, the job it was given, what
/// it does now or its last tool, the tools it ran and how long, and on a
/// click its last words whole. Claude's `Agent` and Codex's collab agents
/// fill the same snapshot; Apple's runner starts none. It redraws when the
/// snapshot changes, never on a clock: the time is the call's own.
struct SubagentLane: View {
    let record: ToolRecord
    let agent: SubagentSnapshot
    @State private var open = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func tone(_ s: SubagentSnapshot.Status) -> MentionCardModel.Tone {
        switch s { case .running: .working; case .done: .done; case .failed: .alarm }
    }

    nonisolated static func stateWord(_ s: SubagentSnapshot.Status) -> String {
        switch s { case .running: "Working"; case .done: "Done"; case .failed: "Failed" }
    }

    /// "6 tools · 1 m 12 s": what it ran, and for how long once it ended.
    nonisolated static func meta(tools: Int, duration: TimeInterval?) -> String {
        var parts: [String] = []
        if tools > 0 { parts.append("\(tools) tool\(tools == 1 ? "" : "s")") }
        if let d = duration { parts.append(d < 60 ? "\(Int(d)) s" : "\(Int(d) / 60) m \(Int(d) % 60) s") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Image(systemName: "person.2").font(.system(size: 11)).foregroundStyle(SettingsTheme.accent)
                Text(agent.name.isEmpty ? "Subagent" : agent.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                MentionPill(text: Self.stateWord(agent.status), tone: Self.tone(agent.status))
                Spacer(minLength: 6)
                Text(Self.meta(tools: agent.tools, duration: record.duration)).font(.system(size: 11)).foregroundStyle(.secondary)
                if !agent.lastText.isEmpty {
                    Button { open.toggle() } label: {
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(open ? 180 : 0)).frame(width: 20, height: 20).contentShape(.rect)
                    }
                    .buttonStyle(.plain).help(open ? "Hide what it said" : "Show what it said")
                }
            }
            let job = record.detail.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            if !job.isEmpty { Text(job).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1) }
            if agent.status == .running {
                Label(agent.activity.isEmpty ? (agent.lastTool.isEmpty ? "Starting" : agent.lastTool) : agent.activity, systemImage: "arrow.right")
                    .font(.system(size: 11.5)).foregroundStyle(InspectorInk.working).lineLimit(1)
            } else if !open, let first = agent.lastText.split(whereSeparator: \.isNewline).first {
                Text(String(first)).font(.system(size: 11.5)).lineLimit(2)
                    .foregroundStyle(agent.status == .failed ? InspectorInk.removed : .primary)
            }
            if open {
                MarkdownView(text: agent.lastText, baseSize: AgentTypography.current.small, tint: .primary,
                             lineSpacing: AgentTypography.current.lineSpacing, codeFill: Color.primary.opacity(0.07))
                    .textSelection(.enabled)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(SettingsTheme.card, in: .rect(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(SettingsTheme.cardStroke, lineWidth: 1))
        .padding(.leading, 22)
        .animation(Motion.fade(reduceMotion), value: open)
    }
}
