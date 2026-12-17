import SwiftUI
import LunaDesign
import BuddyEngine

/// The agent's plan over the composer (docs/notch/SESSION-ROADMAP.md §2.5): the
/// step under way, "3 of 7" and a meter; a click lists every step, done ones
/// struck through. From each engine's own plan (`SessionPlan`); hidden with
/// none. Nothing in it moves by itself: it redraws when the plan changes.
struct PlanStrip: View {
    let steps: [PlanStep]
    var working = false
    @State private var open = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let current = SessionPlan.current(steps) {
            VStack(alignment: .leading, spacing: 6) {
                if open {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                            row(step, number: i + 1)
                        }
                    }
                    .padding(.bottom, 2)
                    .transition(.opacity)
                }
                Button { open.toggle() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "list.bullet.clipboard").foregroundStyle(SettingsTheme.accent)
                        Text(SessionPlan.place(steps) ?? "").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            .monospacedDigit()
                        Text(current.step.text).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            .foregroundStyle(current.step.status == .active && working ? InspectorInk.working : .primary)
                        Spacer(minLength: 8)
                        MeterBar(fraction: Double(SessionPlan.done(steps)) / Double(steps.count),
                                 tint: SessionPlan.done(steps) == steps.count ? Color(hex: BotState.finished.hex) : SettingsTheme.accent)
                            .frame(width: 64)
                        Image(systemName: "chevron.up").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                            .rotationEffect(.degrees(open ? 180 : 0))
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(open ? "Hide the plan" : "Show every step of the agent's plan")
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(SettingsTheme.card, in: .rect(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(SettingsTheme.cardStroke, lineWidth: 1))
            .animation(Motion.fade(reduceMotion), value: open)
        }
    }

    private func row(_ step: PlanStep, number: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: step.status == .done ? "checkmark.circle.fill" : step.status == .active ? "circle.dotted.circle" : "circle")
                .foregroundStyle(step.status == .done ? InspectorInk.added : step.status == .active ? InspectorInk.working : Color.secondary)
            Text(step.text).font(.system(size: 12, weight: step.status == .active ? .semibold : .regular))
                .foregroundStyle(step.status == .done ? .secondary : .primary)
                .strikethrough(step.status == .done, color: .secondary)
        }
    }
}
