import SwiftUI
import LunaDesign

/// The Focus tab (.pomodoro), as docs/design/island/island-redesign.html "Focus"
/// draws it: one card on the left for where the focus is (before, running,
/// the end, the break), one on the right for what goes with it (the week,
/// what is held, the buddy's break idea). Which shows is `FocusScreen`.
struct PomodoroView: View {
    var state: IslandState
    var engine: PomodoroEngine
    var session: FocusSession = .shared
    var board: BoardStore = .shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The right card: the board's 250 of its 820, kept in proportion to
    /// whatever width the island opens at (`IslandConst.expandedWidth`).
    static var sideWidth: CGFloat { (IslandConst.expandedWidth * 250 / 820).rounded() }

    var body: some View {
        let screen = FocusScreen.of(phase: engine.phase, isRunning: engine.isRunning, focusInProgress: engine.focusInProgress,
                                    breakWaits: engine.breakWaits, hasRecap: session.recap != nil)
        FocusTabLayout {
            switch screen {
            case .before: FocusBeforeCard(state: state, engine: engine, session: session, board: board)
            case .running: FocusRunningCard(engine: engine, session: session, board: board)
            case .onBreak: FocusBreakCard(engine: engine)
            case .recap:
                if let recap = session.recap { FocusRecapCard(recap: recap, session: session, state: state) }
            }
        } side: {
            switch screen {
            case .before, .onBreak: FocusWeekCard(engine: engine, board: board, goalMinutes: state.pomodoroConfig.dailyGoalMinutes)
            case .running: FocusHeldCard(session: session, rules: state.focusRules)
            case .recap:
                if let recap = session.recap { BreakIdeaCard(idea: recap.idea, voice: Color(hex: state.theme.island)) }
            }
        }
        .animation(Motion.fade(reduceMotion), value: screen)
    }
}

/// The tab's two cards side by side, inside the island's content area.
struct FocusTabLayout<Main: View, Side: View>: View {
    @ViewBuilder let main: () -> Main
    @ViewBuilder let side: () -> Side

    var body: some View {
        HStack(spacing: 10) {
            main().frame(maxWidth: .infinity, maxHeight: .infinity)
            side().frame(width: PomodoroView.sideWidth).frame(maxHeight: .infinity)
        }
        .padding(.leading, IslandConst.contentLeading - IslandContentView.sideInset)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
    }
}

/// A Focus card: the island's #141418 tile, 14-point radius, the board's padding.
struct FocusCard<Content: View>: View {
    @ViewBuilder let content: () -> Content

    static var fill: Color { Color(hex: "#141418") }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) { content() }
            .padding(.horizontal, 13)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Self.fill, in: .rect(cornerRadius: 14, style: .continuous))
    }
}

/// A card's small caps label: "FOCUS ON", "THIS WEEK", "LETS THROUGH".
struct FocusLabel: View {
    let text: String
    var ink: Color = Color.white.opacity(0.45)
    init(_ text: String, ink: Color = Color.white.opacity(0.45)) { self.text = text; self.ink = ink }
    var body: some View {
        Text(text).font(.system(size: 10, weight: .bold)).tracking(0.6).foregroundStyle(ink)
    }
}

/// A quiet token: "Quiet focus on", "P0 messages".
struct FocusToken: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 10.5)).foregroundStyle(NotchInk.secondary).lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(NotchInk.fill, in: .capsule)
    }
}

/// The cycle's pips: done ones in focus red.
struct FocusPips: View {
    let total: Int
    let done: Int
    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<max(1, total), id: \.self) { i in
                Circle().fill(i < done ? Color(hex: NotchInk.focus) : Color.white.opacity(0.2)).frame(width: 7, height: 7)
            }
        }
        .accessibilityLabel("\(done) of \(total) focus sessions done")
    }
}
