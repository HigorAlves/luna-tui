import SwiftUI
import LunaDesign
import BuddyEngine

/// The clocks and budgets as the board draws them: amber from 80 %, red past
/// it, the bar in the theme's colour below that. Never animated: a clock
/// turns when the board redraws (`BoardStore.clockTick`), not on a timer of its own.
enum ClockInk {
    @MainActor static func fill(_ tone: BoardClocks.Clock.Tone) -> Color {
        switch tone {
        case .plain: SettingsTheme.accent
        case .warn: Color(hex: BotState.approval.hex)
        case .over: Color(hex: BotState.error.hex)
        }
    }

    @MainActor static func ink(_ tone: BoardClocks.Clock.Tone) -> Color {
        switch tone {
        case .plain: .primary
        case .warn: InspectorInk.approval
        case .over: InspectorInk.removed
        }
    }

    @MainActor static func wash(_ tone: BoardClocks.Clock.Tone) -> Color {
        switch tone {
        case .plain: Color.primary.opacity(0.05)
        case .warn: Color(hex: BotState.approval.hex).opacity(0.16)
        case .over: Color(hex: BotState.error.hex).opacity(0.15)
        }
    }

    static func tone(_ line: BoardBudget.Line) -> BoardClocks.Clock.Tone {
        line.fraction >= 1 ? .over : line.fraction >= 0.8 ? .warn : .plain
    }
}

/// A 6 pt bar on a faint track, with ticks at 80 and 90 % for a budget.
struct ClockBar: View {
    let fraction: Double
    let tone: BoardClocks.Clock.Tone
    var ticks = false

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.07))
                Capsule().fill(ClockInk.fill(tone)).frame(width: fraction > 0 ? max(4, g.size.width * min(1, fraction)) : 0)
                if ticks {
                    ForEach([0.8, 0.9], id: \.self) { t in
                        Rectangle().fill(Color.primary.opacity(0.25)).frame(width: 1, height: 12).offset(x: g.size.width * t, y: -3)
                    }
                }
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

/// A budget as a row: "Today  $8.40 of $10" over a bar with its 80 and 90 % ticks.
struct BudgetRow: View {
    let title: String
    let line: BoardBudget.Line

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 12))
                Spacer()
                Text(BoardBudget.money(line.spent)).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(ClockInk.ink(ClockInk.tone(line)))
                Text("of \(BoardBudget.money(line.limit))").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            ClockBar(fraction: line.fraction, tone: ClockInk.tone(line), ticks: true)
        }
        .accessibilityElement(children: .combine)
    }
}
