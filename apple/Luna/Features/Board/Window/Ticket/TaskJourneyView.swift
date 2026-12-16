import LunaMachine
import SwiftUI
import BuddyEngine
import LunaDesign

/// The journey strip, as the Luna UI Study's TaskDetail draws it under the chips: the machine's eight stages, how long each took, the
/// current one tinted "18m · now", the ones to come greyed behind dashed joins.
struct TaskJourneyView: View {
    let steps: [TaskJourney.Step]
    /// One line the machine writes of a stage, under its time.
    var summaries: [String: String] = [:]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(steps.enumerated()), id: \.element.id) { i, step in
                if i > 0 { join(dashed: step.state == .next) }
                stepView(step)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(WindowChrome.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
        .accessibilityElement(children: .contain)
    }

    private func stepView(_ step: TaskJourney.Step) -> some View {
        let next = step.state == .next, now = step.state == .now
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Image(systemName: BoardStage.allCases.first { $0.name == step.stage }?.symbol ?? "circle").font(.system(size: 10.5))
                Text(step.stage).font(.system(size: 11.5, weight: next ? .medium : .semibold))
            }
            .foregroundStyle(now ? InspectorInk.working : next ? Color.secondary.opacity(0.75) : Color.primary)
            Text(step.time ?? " ").font(.system(size: 10.5)).foregroundStyle(next ? Color.secondary.opacity(0.6) : Color.secondary).monospacedDigit()
            if let line = summaries[step.stage] { Text(line).font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1).frame(maxWidth: 150, alignment: .leading) }
        }
        .lineLimit(1).fixedSize()
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(now ? Color(hex: BotState.working.hex).opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(step.stage)\(step.time.map { ", \($0)" } ?? "")\(next ? ", not reached" : "")")
    }

    private func join(dashed: Bool) -> some View {
        Line()
            .stroke(Color.primary.opacity(dashed ? 0.15 : 0.3), style: StrokeStyle(lineWidth: 1.5, dash: dashed ? [3, 2] : []))
            .frame(height: 1.5).frame(minWidth: 6, maxWidth: .infinity)
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path { Path { $0.move(to: CGPoint(x: 0, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) } }
    }
}
