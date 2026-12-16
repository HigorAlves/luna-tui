import SwiftUI
import BuddyEngine
import LunaDesign

/// The Session tab, fuller (GxInspector, pin 25; Labs: Session tools): what
/// fills the context in six rows (Claude Code's own count; Codex's messages
/// and free), the run's MCP servers, skills and plugins, memory files and
/// the agent's version, from the run's own start message, held in memory.
struct SessionDetailsCards: View {
    let session: AgentSession

    /// Claude's count as last asked; Codex's from its tokens.
    nonisolated static func breakdown(_ s: AgentSession) -> ContextBreakdown? {
        if let b = s.breakdown { return b }
        guard s.kind == .codex, let used = s.contextUsed, let window = s.contextWindow, window > 0 else { return nil }
        return ContextBreakdown.codex(used: used, window: window)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let b = Self.breakdown(session) { context(b) }
            if let d = session.details {
                if !d.servers.isEmpty { servers(d) }
                if !d.skills.isEmpty || !d.plugins.isEmpty { skills(d) }
            }
            if let files = session.breakdown?.memoryFiles, !files.isEmpty { memory(files) }
            if let version = session.details?.version {
                HStack {
                    Text("Agent").font(.system(size: 11.5)).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(session.kind.displayName) \(version)").font(.system(size: 11.5)).monospacedDigit()
                }
                .padding(.horizontal, 2)
            }
        }
    }

    private func heading(_ text: String, trailing: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(text.uppercased()).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary).kerning(0.4)
            Spacer()
            if let trailing { Text(trailing).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit() }
        }
    }

    private func context(_ b: ContextBreakdown) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                heading("What fills the context")
                Text("\(b.percent)%").font(.system(size: 18, weight: .semibold)).monospacedDigit()
                Text(b.headline).font(.system(size: 11.5)).foregroundStyle(.secondary).monospacedDigit()
            }
            ForEach(b.rows) { row in
                HStack(spacing: 8) {
                    Text(row.label).font(.system(size: 12)).frame(width: 96, alignment: .leading)
                    InspectorMeter(fraction: b.window > 0 ? Double(row.tokens) / Double(b.window) : 0)
                        .opacity(row.kind == .free ? 0.45 : 1)
                    Text(ContextBreakdown.short(row.tokens)).font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .monospacedDigit().frame(width: 44, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
            Text(session.kind == .codex ? "Codex says messages and free only." : "Claude Code's own count, asked when the tab opens.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .inspectorCard(padding: EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
    }

    private func servers(_ d: SessionDetails) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            heading("MCP servers", trailing: "\(d.servers.count)")
            ForEach(d.servers) { s in
                HStack(spacing: 8) {
                    Image(systemName: s.failed ? "exclamationmark.triangle" : "server.rack")
                        .font(.system(size: 11)).foregroundStyle(s.failed ? Color(hex: BotState.approval.hex) : .secondary)
                    Text(s.name).font(.system(size: 12)).lineLimit(1)
                    Spacer()
                    Text(s.words).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
        }
        .inspectorCard(padding: EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
    }

    private func skills(_ d: SessionDetails) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            heading("Skills and plugins", trailing: d.skillsLine)
            let shown = Array(d.skills.prefix(3))
            WrapLayout(spacing: 6) {
                ForEach(shown, id: \.self) { InspectorPill(text: $0, fill: Color.primary.opacity(0.06), ink: .primary) }
                if d.skills.count > shown.count {
                    InspectorPill(text: "+\(d.skills.count - shown.count)", fill: Color.primary.opacity(0.06), ink: .secondary)
                        .help(d.skills.dropFirst(3).joined(separator: ", "))
                }
            }
        }
        .inspectorCard(padding: EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
    }

    private func memory(_ files: [ContextBreakdown.MemoryFile]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            heading("Memory files")
            ForEach(files) { f in
                HStack {
                    Text(SessionFacts.folder(URL(fileURLWithPath: f.path))).font(.system(size: 11.5, design: .monospaced))
                        .lineLimit(1).truncationMode(.head).help(f.path)
                    Spacer()
                    Text(ContextBreakdown.short(f.tokens)).font(.system(size: 11.5)).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        .inspectorCard(padding: EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
    }
}
