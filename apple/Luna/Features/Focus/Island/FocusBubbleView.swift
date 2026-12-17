import SwiftUI
import LunaDesign

/// The focus timer's own bubble, beside the closed island (the NFL's second,
/// minimal bubble): while focus runs it never takes the rung, so the rung
/// stays free for what needs you, what's running and what's next
/// (docs/design/island/island-redesign.html, "Closed"). The one exception to "the
/// closed island shows one rung".
enum FocusBubble {
    /// The gap between the island and the bubble.
    static let gap: CGFloat = 6
    static let height: CGFloat = 24

    /// Whether the bubble shows: only beside a closed island, while a focus
    /// session or its break runs. Hidden, the island draws nothing for it.
    static func shows(mode: IslandMode, focusRunning: Bool) -> Bool {
        mode == .compact && focusRunning
    }
}

/// The bubble itself: the time left in the phase's colour and, in quiet
/// focus, a short note after it ("3 held"). The time changes once a second
/// (`PomodoroEngine.display`, its 1 Hz tick): no clock of its own.
struct FocusBubbleView: View {
    let display: String
    let phase: PomodoroPhase
    /// A short line after the time; nil shows the time alone.
    var note: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let ink = NotchInk.text(phase.accentHex)
        HStack(spacing: 6) {
            Text(display)
                .font(.system(size: 11.5, weight: .bold, design: .rounded)).monospacedDigit()
                .foregroundStyle(ink)
                .contentTransition(.numericText(countsDown: true))
                .animation(Motion.tick(reduceMotion), value: display)
            if let note {
                Text(note).font(.system(size: 11, weight: .medium)).foregroundStyle(NotchInk.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: FocusBubble.height)
        .background(Color.black, in: Capsule())
        .fixedSize()
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(note.map { "Focus \(display), \($0)" } ?? "Focus \(display)")
    }
}

/// The header's Focus tab: while a focus runs and the tab is on, its name
/// carries the time in focus red ("Focus 18:42"). A view of its own, so the
/// engine's 1 Hz tick redraws this tab alone, never the whole header.
struct FocusHeaderTab: View {
    let isOn: Bool
    let accent: Color
    let dot: IslandTab.Dot?
    var engine: PomodoroEngine = .shared
    let action: () -> Void

    var body: some View {
        let running = isOn && engine.focusInProgress && engine.phase.isFocus
        NotchTab(symbol: IslandTab.focus.symbol, label: running ? "Focus \(engine.display)" : IslandTab.focus.label,
                 isOn: isOn, accent: running ? NotchInk.text(NotchInk.focus) : accent, dot: dot, action: action)
    }
}

/// The header's "quiet · 3 held", right of the camera, while a quiet focus runs.
struct FocusHeaderNote: View {
    var session: FocusSession = .shared
    var state: IslandState = .shared

    var body: some View {
        if session.focusing, let words = FocusGate.headerWords(quiet: state.focusRules.quiet, held: session.heldNow().count) {
            Text(words).font(.system(size: 11)).foregroundStyle(NotchInk.tertiary).lineLimit(1).padding(.trailing, 4)
        }
    }
}
