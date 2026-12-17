import SwiftUI
import LunaDesign

extension AskFlow.Phase {
    /// The island view a phase shows on: `.ask` while Luna works and waits
    /// (read height), `.askDone` once it has said something (glance); none idle.
    var islandView: IslandView? {
        switch AskFlow.height(for: self) {
        case .read?:   .ask
        case .glance?: .askDone
        case nil:      nil
        }
    }
}

/// Ask Luna in the notch, while it works: the take as it is heard, the model
/// reading it, Luna's question as up to four numbered choices, and the plan
/// with a line a window, waiting for ⏎. Speak's look: content beside the
/// buddy on the rail, the title in bold, the words in grey until they settle.
///
/// It reads `AskController.phase` and nothing else of the flow; its keys are
/// the island's (`takeKeys`), so this view has no monitor of its own. Nothing
/// loops in SwiftUI: the wave is `VoiceWave`, the dots `TypingDotsView`, both
/// Core Animation's.
struct AskIslandView: View {
    let ask: AskController
    /// What lights: the buddy's island colour.
    let accent: SnapAccent
    let theme: BuddyTheme
    let buddyName: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(IslandState.self) private var islandState
    /// The choice under the pointer.
    @State private var hovered: Int?

    static let secondary = Color(hex: "#A3A5AC")
    static let faint = Color(hex: "#6E7276")
    /// A plan's lines shown before "and N more".
    static let mostLines = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            switch ask.phase {
            case .listening: listening
            case .thinking(let heard): thinking(heard)
            case .asking(let question): asking(question)
            case .preview(let plan, let others): preview(plan, others: others, running: false)
            case .running(let plan): preview(plan, others: false, running: true)
            case .idle, .done, .refused, .failed: EmptyView()
            }
        }
        .foregroundStyle(Color.white.opacity(0.94))
        .padding(.leading, IslandConst.contentLeading - 10)
        .padding(.trailing, 18)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(Motion.fade(reduceMotion), value: ask.phase)
    }

    // MARK: - Phases

    private var listening: some View {
        let words = ask.listeningWords
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(Color(hex: "#F2726B")).frame(width: 7, height: 7)
                Text("Listening").font(.system(size: 11, weight: .semibold))
                Spacer()
                Text("Ask \(buddyName) · hold \(shortcut)").font(.system(size: 10.5)).foregroundStyle(Self.secondary)
            }
            VoiceWave(level: ask.voice.level)
                .frame(width: 186, height: 32)
                .accessibilityLabel("Listening")
            Group {
                if words.settled.isEmpty && words.volatile.isEmpty {
                    Text("Say what you want: “put Safari on the left”.").foregroundStyle(Self.secondary)
                } else {
                    Text(Self.heard(settled: words.settled, volatile: words.volatile))
                }
            }
            .font(.system(size: 13))
            .lineLimit(3)
            Spacer(minLength: 0)
            Text("Let go when you're done. The microphone is on only while you hold.")
                .font(.system(size: 10.5)).foregroundStyle(Self.faint)
        }
    }

    private func thinking(_ heard: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Thinking").font(.system(size: 14, weight: .bold))
            Text(heard).font(.system(size: 12.5))
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.10)))
                .lineLimit(3)
            HStack(spacing: 6) {
                Text(buddyName.uppercased()).font(.system(size: 9, weight: .bold)).foregroundStyle(Color(hex: theme.island))
                TypingDotsView(color: accent.color)
            }
            Spacer(minLength: 0)
            Text("Nothing moves until you say so.").font(.system(size: 10.5)).foregroundStyle(Self.faint)
        }
    }

    private func asking(_ question: AskQuestion) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(question.title).font(.system(size: 14, weight: .bold)).lineLimit(1)
            VStack(spacing: 2) {
                ForEach(question.options, id: \.id) { option in
                    AskOptionRow(option: option, accent: accent, lit: hovered == option.id) {
                        Task { await ask.answer(option) }
                    }
                    .onHover { inside in
                        if inside { hovered = option.id } else if hovered == option.id { hovered = nil }
                    }
                }
            }
            Spacer(minLength: 0)
            Text("\(question.hint) · hold \(shortcut) · esc").font(.system(size: 10.5)).foregroundStyle(Self.faint)
        }
    }

    private func preview(_ plan: ActionPlan, others: Bool, running: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline) {
                Text(running ? "Moving them" : Self.title(for: plan)).font(.system(size: 14, weight: .bold)).lineLimit(1)
                Spacer()
                if !running {
                    Text("Nothing has moved yet").font(.system(size: 10.5)).foregroundStyle(Self.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(Self.shownLines(plan.lines, max: Self.mostLines).enumerated()), id: \.offset) { index, line in
                    self.line(line, more: index == Self.mostLines)
                }
            }
            .opacity(running ? 0.55 : 1)
            Spacer(minLength: 0)
            HStack(spacing: 7) {
                if running {
                    TypingDotsView(color: accent.color)
                } else {
                    PrimaryButton(Self.confirmTitle(for: plan)) { Task { await ask.confirm() } }
                    if others { SecondaryButton("Other ways ⇥") { ask.otherWays() } }
                }
                Spacer()
                if !running { Text("esc").font(.system(size: 10.5)).foregroundStyle(Self.faint) }
            }
        }
    }

    /// "Safari → left half": the app in white, where it goes in grey.
    private func line(_ line: String, more: Bool) -> some View {
        let (what, to) = Self.split(line)
        return HStack(spacing: 8) {
            Circle().fill(more ? Self.faint : accent.color).frame(width: 6, height: 6)
            Text(what).font(.system(size: 12, weight: more ? .regular : .medium))
                .foregroundStyle(more ? Self.secondary : Color.white.opacity(0.94))
            if !to.isEmpty {
                Image(systemName: "arrow.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Self.faint)
                Text(to).font(.system(size: 12)).foregroundStyle(Color(hex: "#C9CCD2"))
            }
        }
        .lineLimit(1)
        .frame(height: 16)
    }

    // MARK: - Words

    private var shortcut: String { islandState.actions.askShortcut.display }

    /// Settled words white, the ones the recognizer may still change grey.
    static func heard(settled: String, volatile: String) -> AttributedString {
        var out = AttributedString(settled)
        out.foregroundColor = Color.white
        guard !volatile.isEmpty else { return out }
        var rest = AttributedString((settled.isEmpty ? "" : " ") + volatile)
        rest.foregroundColor = secondary
        return out + rest
    }

    /// The first `max` lines, then "and N more" for the rest.
    nonisolated static func shownLines(_ lines: [String], max: Int) -> [String] {
        guard lines.count > max else { return lines }
        return Array(lines.prefix(max)) + ["and \(lines.count - max) more"]
    }

    /// A plan line's two halves, either side of its arrow.
    nonisolated static func split(_ line: String) -> (String, String) {
        guard let arrow = line.range(of: " → ") else { return (line, "") }
        return (String(line[..<arrow.lowerBound]), String(line[arrow.upperBound...]))
    }

    /// What the preview is titled: how many windows will move, or the one
    /// thing a plan without moves does ("Focus for 50 minutes").
    nonisolated static func title(for plan: ActionPlan) -> String {
        let n = plan.moves.count
        guard n > 0 else { return plan.lines.first ?? "Ready" }
        return n == 1 ? "1 window will move" : "\(n) windows will move"
    }

    /// The button that runs it: Move them for windows, Do it for the rest.
    nonisolated static func confirmTitle(for plan: ActionPlan) -> String {
        plan.moves.isEmpty ? "Do it ⏎" : "Move them ⏎"
    }
}
