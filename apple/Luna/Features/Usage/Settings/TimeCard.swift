import SwiftUI
import Charts
import UniformTypeIdentifiers

/// Usage's Time card: where the board's time went in the range, estimated
/// against actual by label, how old Intake is, and the CSV.
struct TimeCard: View {
    let days: Int
    @Environment(BoardStore.self) private var store

    var body: some View {
        let insights = TimeInsights(board: store.board, today: store.today, days: days)
        UsageCard(title: "Where the time went", subtitle: insights.accuracyLine ?? "From the board's finished tasks and their timers") {
            if insights.done.isEmpty {
                Text("Nothing finished on the board in this range yet. Estimates and focus on a task fill this in.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                Chart {
                    ForEach(insights.byLabel) { row in
                        BarMark(x: .value("Minutes", row.estimated), y: .value("Label", row.label))
                            .foregroundStyle(by: .value("Kind", "Estimated"))
                            .position(by: .value("Kind", "Estimated"))
                        BarMark(x: .value("Minutes", row.actual), y: .value("Label", row.label))
                            .foregroundStyle(by: .value("Kind", "Actual"))
                            .position(by: .value("Kind", "Actual"))
                            .annotation(position: .trailing) {
                                Text(BoardLogic.duration(minutes: row.actual)).font(.system(size: 10)).foregroundStyle(.secondary)
                            }
                    }
                }
                .chartForegroundStyleScale(["Estimated": ChartPalette.track, "Actual": ChartPalette.accent])
                .chartXAxis {
                    AxisMarks { v in
                        AxisGridLine()
                        AxisValueLabel { if let m = v.as(Int.self) { Text(BoardLogic.duration(minutes: m)) } }
                    }
                }
                .frame(height: CGFloat(max(2, insights.byLabel.count)) * 34 + 30)
            }
            HStack(alignment: .top, spacing: 24) {
                stat("\(insights.done.count) of \(max(insights.planned, insights.done.count))", "planned tasks done, \(insights.rolled) rolled over")
                if let avg = insights.intakeAverageDays {
                    stat("\(Int(avg.rounded())) days", insights.intakeOldest.map { "average age in Intake; oldest: \($0.title)" } ?? "average age in Intake")
                }
                Spacer()
                Button("Export CSV…", systemImage: "square.and.arrow.down") { export(insights) }
                    .controlSize(.small).disabled(insights.done.isEmpty)
            }
        }
    }

    private func stat(_ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.system(size: 17, weight: .semibold)).monospacedDigit()
            Text(caption).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: 220, alignment: .leading)
    }

    private func export(_ insights: TimeInsights) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Luna time \(store.today).csv"
        if panel.runModal() == .OK, let url = panel.url {
            try? Data(insights.csv(board: store.board).utf8).write(to: url, options: .atomic)
        }
    }
}
