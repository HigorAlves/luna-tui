import SwiftUI
import LunaDesign

/// The inspector's Processes (docs/notch/SESSION-ROADMAP.md §2.7): what the agent
/// left running in the background — its words, the port it names, since
/// when, and how it ended — with Stop on one still running (the agent's own
/// stop: Claude's `stop_task`), from the click only. Shown only once a
/// session has one; Codex's and Apple's never do.
struct ProcessesTab: View {
    @Environment(AgentSessionStore.self) private var sessionStore
    let session: AgentSession
    @State private var stopping: Set<String> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(session.processes.reversed()) { p in row(p) }
            }
            .padding(16)
        }
    }

    private func row(_ p: SessionProcess) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: p.port != nil ? "network" : "terminal").foregroundStyle(SettingsTheme.accent)
                Text(p.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(2)
                Spacer(minLength: 6)
                MentionPill(text: Self.word(p.status), tone: Self.tone(p.status))
            }
            HStack(spacing: 10) {
                Text("Started " + p.startedAt.formatted(date: .omitted, time: .shortened)).foregroundStyle(.secondary)
                if let end = p.endedAt { Text("ended " + end.formatted(date: .omitted, time: .shortened)).foregroundStyle(.secondary) }
                if let port = p.port, p.status == .running, let url = URL(string: "http://localhost:\(port)") {
                    Link("localhost:\(port)", destination: url)
                }
                Spacer()
                if p.status == .running {
                    Button(stopping.contains(p.id) ? "Stopping…" : "Stop") {
                        stopping.insert(p.id)
                        let (pid, sid) = (p.id, session.id)
                        Task { if !(await sessionStore.stopProcess(pid, in: sid)) { stopping.remove(pid) } }
                    }
                    .controlSize(.small).disabled(stopping.contains(p.id))
                    .help("Ask the agent to stop this process")
                }
            }
            .font(.system(size: 11.5))
        }
        .padding(12)
        .background(SettingsTheme.card, in: .rect(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(SettingsTheme.cardStroke, lineWidth: 1))
    }

    nonisolated static func word(_ s: SessionProcess.Status) -> String {
        switch s { case .running: "Running"; case .completed: "Finished"; case .failed: "Failed"; case .stopped: "Stopped" }
    }

    nonisolated static func tone(_ s: SessionProcess.Status) -> MentionCardModel.Tone {
        switch s { case .running: .working; case .completed: .done; case .failed: .alarm; case .stopped: .plain }
    }
}
