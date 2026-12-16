import SwiftUI
import LunaDesign

/// One prompt on two engines, side by side (docs/notch/SESSION-ROADMAP.md §4.16):
/// a column each, its engine, state and what it changed over its own thread.
/// A click on a column makes it the one the composer talks to; Keep this one,
/// after a confirmation, applies that run's changes to the project's folder
/// and closes the other (`CompareRunner.keep`).
struct CompareColumns: View {
    let runs: [AgentSession]
    let selected: UUID
    let onSelect: (UUID) -> Void
    @State private var keeping: AgentSession?
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle").font(.system(size: 12)).foregroundStyle(InspectorInk.removed)
                    .padding(.horizontal, 16).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 0) {
                ForEach(Array(runs.enumerated()), id: \.element.id) { i, run in
                    if i > 0 { Divider() }
                    column(run)
                }
            }
        }
        .confirmationDialog("Keep \(keeping?.kind.displayName ?? "this") run?", isPresented: Binding(get: { keeping != nil }, set: { if !$0 { keeping = nil } })) {
            Button("Keep and apply") {
                guard let run = keeping else { return }
                Task {
                    do { try await CompareRunner.keep(run.id); onSelect(run.id) }
                    catch { failure = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its changes are applied to \(keeping?.compareBase?.lastPathComponent ?? "the project")'s files (your index is left alone). The other run's session is closed and its worktree removed; its branch stays.")
        }
    }

    private func column(_ run: AgentSession) -> some View {
        let picked = run.id == selected
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                HarnessLogo(kind: run.kind, size: 14)
                Text(run.kind.displayName).font(.system(size: 12.5, weight: .semibold))
                MentionPill(text: run.statusLabel, tone: Self.tone(run.status))
                Text(CompareRun.changed(run.messages)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 6)
                Button("Keep this one") { keeping = run }
                    .controlSize(.small).disabled(run.isBusy)
                    .help(run.isBusy ? "Wait for the run to end" : "Apply this run's changes to the project and close the other")
            }
            .padding(.horizontal, 12).frame(height: 40)
            .background(picked ? SettingsTheme.accentWash : SettingsTheme.card)
            .contentShape(.rect)
            .onTapGesture { onSelect(run.id) }
            Divider()
            AgentThreadView(session: run).id(run.id)
                .contentShape(.rect)
                .simultaneousGesture(TapGesture().onEnded { onSelect(run.id) })
        }
        .frame(maxWidth: .infinity)
    }

    nonisolated static func tone(_ s: AgentStatus) -> MentionCardModel.Tone {
        switch s {
        case .working, .starting: .working
        case .approval, .question: .waiting
        case .failed: .alarm
        case .idle, .ended: .done
        }
    }
}
