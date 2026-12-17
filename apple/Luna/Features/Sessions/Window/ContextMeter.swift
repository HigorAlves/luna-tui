import SwiftUI
import LunaDesign
import BuddyEngine

/// The context meter's popover (docs/notch/SESSION-ROADMAP.md §2.8): how much of
/// the model's context the session holds, the study's meter (amber from
/// 80 %, red from 95 %), and Compact now — `/compact` to the session, which
/// Claude Code takes as a prompt, Codex as `thread/compact/start` and Apple's
/// runner as a summary of the earlier turns. Only while no turn runs.
struct ContextMeter: View {
    let fraction: Double
    let line: String
    let compacting: Bool
    let canCompact: Bool
    let onCompact: () -> Void

    nonisolated static let warnAt = 0.8
    nonisolated static let overAt = 0.95

    /// A turn running or waiting on you finishes first; a compact then starts a turn of its own.
    nonisolated static func canCompact(_ status: AgentStatus) -> Bool {
        switch status {
        case .idle, .failed: true
        default: false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("CONTEXT").font(.system(size: 11, weight: .bold)).tracking(0.6).foregroundStyle(SettingsTheme.accent)
            HStack {
                Text(line).font(.system(size: 13, weight: .semibold))
                Spacer()
            }
            MeterBar(fraction: fraction, tint: fraction >= Self.overAt ? Color(hex: BotState.error.hex)
                     : fraction >= Self.warnAt ? Color(hex: BotState.approval.hex) : SettingsTheme.accent, tick: Self.warnAt)
            Text(fraction >= Self.warnAt
                 ? "Nearly full: the agent will soon summarize on its own. Compact now to choose the moment."
                 : "Compacting turns the earlier conversation into a summary the next turns carry.")
                .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(compacting ? "Compacting…" : "Compact now", action: onCompact)
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .disabled(compacting || !canCompact)
                    .help(canCompact ? "Summarize the earlier conversation now" : "Wait for the turn to end")
            }
        }
        .padding(14)
        .frame(width: 280)
    }
}
