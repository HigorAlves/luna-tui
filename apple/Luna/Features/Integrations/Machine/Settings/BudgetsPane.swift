import SwiftUI
import LunaMachine
import LunaDesign

/// Settings → Machine → Budgets: the day's ceiling on every ticket's spend and each project's month, as
/// the machine counts them. A limit is set from Return in its field; empty lifts it. A ticket over one waits
/// in the queue, its state kept, until a person raises it.
struct BudgetsPane: View {
    let desk: BudgetDesk
    let projects: ProjectDesk
    @State private var refused: [String: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MachinePaneLead(text: "What the Harness may spend before it holds new work: a day across every project, and each project's month.")
            if let problem = desk.problem { MachineAwayStrip(off: "Budgets can't be read", detail: problem) }
            if let notice = desk.notice { SettingsFootnote(text: notice) }
            SettingsSectionHeader(title: "Today", symbol: "sun.max")
            SettingsCard { row(title: "Every project", scope: .day, id: "today", budget: desk.day) }
            SettingsSectionHeader(title: "Projects, this month", symbol: "folder").padding(.top, 6)
            SettingsCard {
                if let list = projects.projects, !list.isEmpty {
                    ForEach(list) { p in row(title: p.slug, scope: .project, id: p.id, budget: desk.project(p.id)) }
                } else {
                    Text(projects.projects == nil ? "Reading…" : "No project yet: add one in Harness → Projects.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 10)
                }
            }
            SettingsFootnote(text: "A project's pipeline ceiling, in its modal, is a separate cap on its runs. Only your click raises a limit.")
        }
        .task {
            await desk.load()
            if projects.projects == nil { await projects.load() }
        }
    }

    private func row(title: String, scope: MachineBudget.Scope, id: String, budget: MachineBudget?) -> some View {
        let key = "\(scope.rawValue)/\(id)"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text(title).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Text(Self.spent(budget)).font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
                MachineNumberField(label: "Limit for \(title)", value: budget?.limitUsd, unit: "", fallback: "No limit", width: 72) { limit in
                    refused[key] = nil
                    Task { refused[key] = await desk.set(scope, id, limitUsd: limit) }
                }
                .disabled(desk.saving.contains(key) || desk.budgets == nil)
            }
            if let budget, let limit = budget.limitUsd, limit > 0 {
                ClockBar(fraction: budget.spentUsd / limit, tone: ClockInk.tone(BoardBudget.Line(spent: budget.spentUsd, limit: limit)), ticks: true)
            }
            if let why = refused[key] { Text(why).font(.system(size: 11.5)).foregroundStyle(InspectorInk.removed).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }

    /// "$3.50 of $20", "$3.50 spent", "Reading…".
    nonisolated static func spent(_ b: MachineBudget?) -> String {
        guard let b else { return "Nothing spent" }
        guard let limit = b.limitUsd else { return BoardBudget.money(b.spentUsd) + " spent" }
        return "\(BoardBudget.money(b.spentUsd)) of \(BoardBudget.money(limit))"
    }
}
