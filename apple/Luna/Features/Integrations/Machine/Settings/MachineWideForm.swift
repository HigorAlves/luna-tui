import SwiftUI
import LunaMachine
import LunaDesign

/// Settings → Integrations → Machine's machine-wide settings (`settings/machine`): what every project gets
/// unless its own settings say otherwise, applied by the machine without a restart; sent from Save. Under
/// it the structural settings, read-only: each takes a restart of the machine, and a secret one shows no value.
struct MachineWideForm: View {
    let desk: SettingsAreaDesk
    /// Why nothing can be changed now (the machine can't be reached); nil while it can.
    var off: String? = nil

    /// The engine whose cap is being typed: nothing is added until it has a number.
    @State private var addingEngine: String?

    private var v: MachineWideValues { MachineWideValues(values: desk.shown) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "For every project", symbol: "slider.horizontal.3").padding(.top, 10)
            if let problem = desk.problem, !desk.isRead {
                MachineAwayStrip(off: "The Harness-wide settings can't be read", detail: problem)
            } else if !desk.isRead {
                SettingsFootnote(text: "Reading…")
            } else {
                if desk.changedThere { MachineChangedThere() }
                form.disabled(off != nil)
                MachineSaveBar(isDirty: desk.isDirty, isSaving: desk.isSaving, notice: desk.notice, problem: desk.problem, off: off,
                               discard: desk.discard, save: { Task { await desk.save() } })
                fixed
            }
        }
        .task { if !desk.isRead { await desk.load() } }
    }

    @ViewBuilder private var form: some View {
        SettingsCard {
            ChatSettingsRow("At once", hint: "Tickets the Harness runs together") {
                MachineNumberField(label: "At once", value: v.maxConcurrent.map(Double.init), unit: "tickets") { n in edit { $0.maxConcurrent = n.map { Int($0) } } }
            }
            ChatSettingsRow("Per repository") {
                MachineNumberField(label: "Per repository", value: v.maxPerRepo.map(Double.init), unit: "tickets") { n in edit { $0.maxPerRepo = n.map { Int($0) } } }
            }
            ChatSettingsRow("Per stage", hint: "Empty: no limit") {
                MachineNumberField(label: "Per stage", value: v.maxPerStage.map(Double.init), unit: "tickets", fallback: "No limit") { n in edit { $0.maxPerStage = n.map { Int($0) } } }
            }
        }
        SettingsCard {
            ChatSettingsRow("A ticket", hint: "Its ceiling, unless it has its own") {
                MachineNumberField(label: "A ticket's budget", value: v.taskBudgetUsd, unit: "USD", fallback: "No limit") { n in edit { $0.taskBudgetUsd = n } }
            }
            ChatSettingsRow("A day", hint: "Until Budgets sets today's") {
                MachineNumberField(label: "A day's budget", value: v.dayBudgetUsd, unit: "USD", fallback: "No limit") { n in edit { $0.dayBudgetUsd = n } }
            }
            ChatSettingsRow("Engines", hint: "A month, by engine or credential", top: true) { engineBudgets }
        }
        SettingsCard {
            ChatSettingsRow("Pull requests", hint: "How often GitHub is read") {
                MachineNumberField(label: "Pull request poll", value: v.githubPrsSeconds.map(Double.init), unit: "s") { n in edit { $0.githubPrsSeconds = n.map { Int($0) } } }
            }
            ChatSettingsRow("Shipped PRs", hint: "Empty: the repository's own") {
                MachineNumberField(label: "Ship poll", value: v.shipPollMinutes.map(Double.init), unit: "min", fallback: "Each repository's") { n in edit { $0.shipPollMinutes = n.map { Int($0) } } }
            }
            ChatSettingsRow("Code graph") {
                MachineNumberField(label: "Code graph", value: v.graphMinutes.map(Double.init), unit: "min") { n in edit { $0.graphMinutes = n.map { Int($0) } } }
            }
        }
        SettingsCard {
            ChatSettingsRow("Issue intake", hint: "Repositories, as owner/name", top: true) {
                MachineTokensField(label: "Issue intake", values: v.intakeRepos, placeholder: "owner/name", mono: true) { list in edit { $0.intakeRepos = list } }
            }
            ChatSettingsRow("Label", hint: "An issue with it is taken in") {
                MachineField(label: "Issue intake label", placeholder: "luna", value: v.intakeLabel ?? "", width: 140) { t in edit { $0.intakeLabel = t.trimmingCharacters(in: .whitespaces) } }
            }
            ChatSettingsRow("Every") {
                MachineNumberField(label: "Intake every", value: v.intakeEverySeconds.map(Double.init), unit: "s") { n in edit { $0.intakeEverySeconds = n.map { Int($0) } } }
            }
        }
        SettingsCard {
            ChatSettingsRow("Runs kept") {
                MachineNumberField(label: "Runs kept", value: v.runsDays.map(Double.init), unit: "days") { n in edit { $0.runsDays = n.map { Int($0) } } }
            }
            ChatSettingsRow("Worktrees kept") {
                MachineNumberField(label: "Worktrees kept", value: v.worktreesDays.map(Double.init), unit: "days") { n in edit { $0.worktreesDays = n.map { Int($0) } } }
            }
        }
        SettingsSectionHeader(title: "Clocks", symbol: "timer").padding(.top, 4)
        SettingsCard {
            MachineClockRow(title: "Waiting on you", symbol: "hand.raised", subtitle: "How long a ticket may wait at a gate for your answer.",
                            value: v.slaGate) { d in edit { $0.slaGate = d ?? "off" } }
            MachineClockRow(title: "Created → done", symbol: "calendar", subtitle: "A project can set its own in its Clocks tab.",
                            value: v.slaCycle) { d in edit { $0.slaCycle = d ?? "off" } }
        }
        SettingsFootnote(text: "Applied by the Harness as it saves them, without a restart. A project's own settings, in its modal, win over these.")
    }

    private var engineBudgets: some View {
        let budgets = v.engineBudgets
        return VStack(alignment: .leading, spacing: 4) {
            if let engine = addingEngine {
                // A cap is typed before it exists: 0 would hold the engine once it has cost anything.
                HStack(spacing: 6) {
                    Text(engine).font(.system(size: 11.5, design: .monospaced)).frame(width: 110, alignment: .leading)
                    MachineNumberField(label: "\(engine) a month", value: nil, unit: "USD", fallback: "Type a limit") { n in
                        guard let n else { return }
                        edit { var b = $0.engineBudgets; b[engine] = n; $0.engineBudgets = b }
                        addingEngine = nil
                    }
                    Button { addingEngine = nil } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Don't add \(engine)'s budget")
                }
            }
            ForEach(budgets.keys.sorted(), id: \.self) { key in
                HStack(spacing: 6) {
                    Text(key).font(.system(size: 11.5, design: .monospaced)).frame(width: 110, alignment: .leading)
                    MachineNumberField(label: "\(key) a month", value: budgets[key], unit: "USD") { n in
                        edit { var b = $0.engineBudgets; b[key] = n; $0.engineBudgets = b }
                    }
                    Button { edit { var b = $0.engineBudgets; b[key] = nil; $0.engineBudgets = b } } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Remove \(key)'s budget")
                }
            }
            MachineChoice(label: "Add an engine's budget", value: String?.none,
                          choices: [("Add an engine…", nil)] + ProjectChoices.engines.filter { budgets[$0] == nil && !$0.hasPrefix("claude") }.map { ($0, $0) }) { key in
                addingEngine = key
            }
        }
    }

    private func edit(_ change: @escaping (inout MachineWideValues) -> Void) {
        desk.edit { values in
            var w = MachineWideValues(values: values)
            change(&w)
            values = w.values
        }
    }

    @ViewBuilder private var fixed: some View {
        if let list = desk.area?.fixed, !list.isEmpty {
            SettingsSectionHeader(title: "Set where the Harness starts", symbol: "lock").padding(.top, 10)
            SettingsCard {
                ForEach(list) { f in
                    HStack(spacing: 10) {
                        Text(f.name).font(.system(size: 11.5, design: .monospaced)).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(f.value ?? "Set, not shown").font(.system(size: 11.5, design: f.value == nil ? .default : .monospaced))
                            .foregroundStyle(f.value == nil ? .secondary : .primary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        if f.restart { MachineDefaultTag(text: "needs a restart") }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .accessibilityElement(children: .combine)
                }
            }
            SettingsFootnote(text: "Read-only here: change them where the Harness runs, then restart it.")
        }
    }
}
