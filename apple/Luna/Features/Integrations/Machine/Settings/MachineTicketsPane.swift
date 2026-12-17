import SwiftUI
import LunaDesign
import LunaMachine

/// Settings → Machine → Tickets & Planner: Settings → Board's screen over the machine's board (its
/// planner settings, clocks, labels, what shows, the ticket's and the day's budgets).
struct MachineTicketsPane: View {
    let desk: SettingsAreaDesk
    var store: BoardStore = .shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MachinePaneLead(text: "How the Harness's board plans your day, what it shows, its clocks, its labels and what a ticket and a day may spend.")
            BoardSettingsPane(planner: desk)
        }
    }
}

/// The planner's time zone on the machine: what "today" is. Kept as typed, on Return.
struct MachinePlannerTimeZone: View {
    let planner: SettingsAreaDesk
    @State private var refused: String?

    var body: some View {
        SettingsRow(title: "Time zone", symbol: "globe", subtitle: refused ?? "What today is, and when the day turns, on the Harness.") {
            HStack(spacing: 6) {
                MachineField(label: "Time zone", placeholder: "Europe/Lisbon", value: PlannerValues(values: planner.shown).timeZone, mono: true, width: 150) { set($0) }
                Button("This Mac's") { set(TimeZone.current.identifier) }
                    .buttonStyle(InspectorButtonStyle(tone: .plain, height: 20, size: 11, ink: SettingsTheme.accent)).fixedSize()
            }
            .disabled(!planner.isRead || planner.isSaving)
        }
        .task { if !planner.isRead { await planner.load() } }
    }

    private func set(_ zone: String) {
        let z = zone.trimmingCharacters(in: .whitespaces)
        guard !z.isEmpty else { return }
        planner.edit { v in var p = PlannerValues(values: v); p.timeZone = z; v = p.values }
        Task {
            refused = await planner.save() ? nil : planner.problem ?? planner.notice
        }
    }
}

/// Settings → Board's Budgets over the machine's: a ticket's ceiling (`settings/machine`'s taskBudgetUsd)
/// and today's (`PUT /budgets/day/today`). Each kept on Return; empty lifts it.
struct MachineTicketBudgets: View {
    let machineWide: SettingsAreaDesk
    let budgets: BudgetDesk
    @State private var refused: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Budgets", symbol: "dollarsign.circle")
            SettingsCard {
                SettingsRow(title: "Per ticket", symbol: "ticket", subtitle: "Past it, the Harness stops it between stages and asks you. Only your click raises it.") {
                    MachineNumberField(label: "Budget per ticket", value: MachineWideValues(values: machineWide.shown).taskBudgetUsd, unit: "USD", fallback: "No limit", width: 70) { n in
                        machineWide.edit { v in var w = MachineWideValues(values: v); w.taskBudgetUsd = n; v = w.values }
                        Task { refused = await machineWide.save() ? nil : machineWide.problem ?? machineWide.notice }
                    }
                    .disabled(!machineWide.isRead || machineWide.isSaving)
                }
                SettingsRow(title: "Today", symbol: "sun.max", subtitle: budgets.day.map { BudgetsPane.spent($0) } ?? "Past it, nothing new starts; Start says why.") {
                    MachineNumberField(label: "Budget today", value: budgets.day?.limitUsd, unit: "USD", fallback: "No limit", width: 70) { n in
                        Task { refused = await budgets.set(.day, "today", limitUsd: n) }
                    }
                    .disabled(budgets.budgets == nil || budgets.saving.contains("day/today"))
                }
            }
            SettingsFootnote(text: refused ?? budgets.notice ?? "A project's month is in Harness → Budgets. Empty means no limit.")
        }
        .task {
            if !machineWide.isRead { await machineWide.load() }
            if budgets.budgets == nil { await budgets.load() }
        }
    }
}
