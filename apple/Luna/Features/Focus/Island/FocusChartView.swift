import SwiftUI
import LunaDesign

/// THIS WEEK on the Focus tab (docs/design/island/island-redesign.html, "Focus"
/// · before): Monday to Sunday, each day's bar split by project
/// (`FocusWeek`), a dashed line at the daily goal, the streak. A view of its
/// own, reading the history and the board and nothing of the clock: built
/// beside the ring, its date work was redone on every one of the timer's ticks.
struct FocusWeekCard: View {
    var engine: PomodoroEngine
    var board: BoardStore = .shared
    var goalMinutes: Int = 120

    static let chartHeight: CGFloat = 92
    static let barWidth: CGFloat = 18

    var body: some View {
        let week = Self.week(of: engine)
        let days = FocusWeek.days(store: engine.store, board: board.board, today: FocusStore.dayString(from: Date()))
        let legend = FocusWeek.legend(days, board: board.board)
        let colours = Dictionary(uniqueKeysWithValues: legend.map { ($0.projectId, $0.hex) })
        let scale = FocusWeek.scale(days, goalMinutes: goalMinutes)
        FocusCard {
            HStack(spacing: 4) {
                FocusLabel("THIS WEEK")
                Spacer(minLength: 0)
                if week.streak > 0 {
                    Image(systemName: "flame").font(.system(size: 10, weight: .semibold))
                    Text("\(week.streak)-day streak").font(.system(size: 10.5))
                }
            }
            .foregroundStyle(NotchInk.text(NotchInk.needsYou))
            chart(days, colours: colours, scale: scale)
            HStack(spacing: 0) {
                ForEach(days) { d in
                    Text(d.initial).font(.system(size: 10, weight: d.isToday ? .semibold : .regular))
                        .foregroundStyle(d.isToday ? NotchInk.primary : Color.white.opacity(0.45))
                        .frame(maxWidth: .infinity)
                }
            }
            HStack(spacing: 10) {
                ForEach(legend, id: \.projectId) { l in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 2).fill(Color(hex: l.hex)).frame(width: 7, height: 7)
                        Text(l.name).lineLimit(1)
                    }
                }
                if let goal = FocusWeek.goalWords(goalMinutes) { Text(goal) }
                Spacer(minLength: 0)
            }
            .font(.system(size: 10.5)).foregroundStyle(Color.white.opacity(0.6))
        }
    }

    private func chart(_ days: [FocusWeek.Day], colours: [UUID: String], scale: Double) -> some View {
        Canvas { ctx, size in
            let slot = size.width / CGFloat(max(1, days.count))
            for (i, d) in days.enumerated() {
                let x = CGFloat(i) * slot + (slot - Self.barWidth) / 2
                guard d.minutes > 0 else {
                    // A day with nothing still has a stub, so a gap reads as "nothing" and not as missing.
                    ctx.fill(Path(roundedRect: CGRect(x: x, y: size.height - 4, width: Self.barWidth, height: 4), cornerRadius: 2),
                             with: .color(.white.opacity(0.12)))
                    continue
                }
                let height = max(4, CGFloat(d.minutes / scale) * size.height)
                let bar = Path(roundedRect: CGRect(x: x, y: size.height - height, width: Self.barWidth, height: height),
                               cornerRadii: RectangleCornerRadii(topLeading: 3, topTrailing: 3))
                var layer = ctx
                layer.clip(to: bar)
                var y = size.height
                for s in d.segments {
                    let h = CGFloat(s.minutes / d.minutes) * height
                    let hex = s.projectId.flatMap { colours[$0] }
                    layer.fill(Path(CGRect(x: x, y: y - h, width: Self.barWidth, height: h)),
                               with: .color(hex.map { Color(hex: $0) } ?? Color.white.opacity(0.4)))
                    y -= h
                }
            }
            if goalMinutes > 0 {
                let gy = size.height - CGFloat(Double(goalMinutes) / scale) * size.height
                var line = Path()
                line.move(to: CGPoint(x: 0, y: gy))
                line.addLine(to: CGPoint(x: size.width, y: gy))
                ctx.stroke(line, with: .color(.white.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .frame(height: Self.chartHeight)
        .accessibilityLabel("Minutes focused each day this week, by project, against the daily goal")
    }

    /// The history and the streak: nothing that moves with the tick.
    static func week(of engine: PomodoroEngine) -> (days: [FocusDay], streak: Int) {
        (engine.store.lastSevenDays(), engine.store.streak())
    }
}
