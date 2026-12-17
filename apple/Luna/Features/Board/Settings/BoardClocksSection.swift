import LunaMachine
import SwiftUI
import LunaDesign

/// Tickets & Planner's Clocks, in the look Settings → Board had: a row a clock with its glyph, its
/// duration the machine's own SLA (`settings/machine`'s `sla`), kept on Return. Clocks only say: amber from
/// 80 %, red past it, and a stage running long never stops a run. The stage clocks are each project's
/// (Machine → Projects → Clocks).
struct BoardClocksSection: View {
    let machineWide: SettingsAreaDesk
    @State private var refused: String?

    var body: some View {
        let v = MachineWideValues(values: machineWide.shown)
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Clocks", symbol: "timer")
            SettingsCard {
                MachineClockRow(title: "Waiting on you", symbol: "hand.raised",
                                subtitle: "How long a ticket may wait at a gate for your answer. High and Urgent halve it, Low doubles it.",
                                value: v.slaGate) { d in set { $0.slaGate = d ?? "off" } }
                MachineClockRow(title: "Created → done", symbol: "calendar", subtitle: "A project can set its own in its settings.",
                                value: v.slaCycle) { d in set { $0.slaCycle = d ?? "off" } }
            }
            .disabled(!machineWide.isRead || machineWide.isSaving)
            SettingsFootnote(text: refused ?? "The Harness's own clocks: amber from 80 %, red past it. A stage's clock is set per project, in Harness → Projects → Clocks.")
        }
        .task { if !machineWide.isRead { await machineWide.load() } }
    }

    private func set(_ change: @escaping (inout MachineWideValues) -> Void) {
        machineWide.edit { values in
            var w = MachineWideValues(values: values)
            change(&w)
            values = w.values
        }
        Task { refused = await machineWide.save() ? nil : machineWide.problem ?? machineWide.notice }
    }
}
