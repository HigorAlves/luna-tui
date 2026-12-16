import SwiftUI
import LunaMachine
import LunaDesign

/// Settings → Machine → Tickets & Planner: the rituals and their hours, your day with its time zone,
/// the machine's clocks, its budgets, rollover, the timebox's grid and hours, which optional
/// features show, and the labels, all of the machine's board; its refusal is said above.
struct BoardSettingsPane: View {
    @Environment(BoardStore.self) var store
    var planner: SettingsAreaDesk = MachinePanes.planner
    var machineWide: SettingsAreaDesk = MachinePanes.ticketBudgets
    var budgets: BudgetDesk = MachinePanes.budgets

    private func setting<T>(_ kp: WritableKeyPath<BoardSettings, T>) -> Binding<T> {
        Binding(get: { store.board.settings[keyPath: kp] }, set: { v in var s = store.board.settings; s[keyPath: kp] = v; store.setSettings(s) })
    }

    /// An hour of the day, offered only inside `range` (`BoardSettings`'s rules).
    private func time(_ kp: WritableKeyPath<BoardSettings, Int>, in range: ClosedRange<Int>) -> Binding<Date> {
        Binding(get: { TaskWords.date(minute: BoardSettings.clamp(store.board.settings[keyPath: kp], to: range)) }, set: { v in
            let c = Calendar.current.dateComponents([.hour, .minute], from: v)
            var s = store.board.settings
            s[keyPath: kp] = BoardSettings.clamp((c.hour ?? 0) * 60 + (c.minute ?? 0), to: range)
            store.setSettings(s)
        })
    }

    private func timePicker(_ label: String, _ kp: WritableKeyPath<BoardSettings, Int>, in range: ClosedRange<Int>) -> some View {
        DatePicker(label, selection: time(kp, in: range),
                   in: TaskWords.date(minute: range.lowerBound)...TaskWords.date(minute: range.upperBound),
                   displayedComponents: .hourAndMinute)
            .labelsHidden()
            .accessibilityLabel(label)
    }

    /// The workday as its stepper shows it.
    nonisolated static func workdayLabel(_ minutes: Int) -> String {
        minutes == 0 ? "None" : BoardLogic.duration(minutes: minutes)
    }

    var body: some View {
        let settings = store.board.settings
        VStack(alignment: .leading, spacing: 12) {
            if let refusal = store.refusal { MachineAwayStrip(off: "The Harness refused the last change", detail: refusal.why) }
            SettingsSectionHeader(title: "Rituals", symbol: "sunrise")
            SettingsCard {
                SettingsToggleRow(title: "Plan the day and shut it down", symbol: "sunrise",
                                  subtitle: "The buddy asks in the notch at these hours. Never during focus or over an approval.",
                                  isOn: setting(\.rituals))
                if settings.rituals {
                    Divider().padding(.leading, 46)
                    SettingsRow(title: "Daily planning", symbol: "sun.horizon", subtitle: "Before noon: planning is offered until 12:00.") {
                        timePicker("Daily planning", \.planningAt, in: BoardSettings.planningRange)
                    }
                    Divider().padding(.leading, 46)
                    SettingsRow(title: "Daily shutdown", symbol: "moon", subtitle: "From noon on, after planning.") {
                        timePicker("Daily shutdown", \.shutdownAt, in: BoardSettings.shutdownRange)
                    }
                }
            }
            SettingsFootnote(text: "⌘⇧P opens Daily planning on the board at any hour.")

            SettingsSectionHeader(title: "Your day", symbol: "sun.max").padding(.top, 10)
            SettingsCard {
                SettingsRow(title: "Workday", symbol: "gauge.with.dots.needle.50percent",
                            subtitle: "Each day in Today shows its estimated work against this; planning asks when a day goes over.") {
                    let minutes = settings.workdayMinutes
                    SettingsStepper(label: "Workday", value: Self.workdayLabel(minutes), emphasized: minutes != 0,
                                    canDecrement: minutes > 0, canIncrement: minutes < BoardSettings.workdayRange.upperBound,
                                    decrement: { setWorkday(BoardSettings.workday(minutes, steppingUp: false)) },
                                    increment: { setWorkday(BoardSettings.workday(minutes, steppingUp: true)) })
                }
                MachinePlannerTimeZone(planner: planner)
            }
            SettingsFootnote(text: "In 15-minute steps, from 1 hour to 16; below an hour it is off.")

            MachineTicketBudgets(machineWide: machineWide, budgets: budgets).padding(.top, 10)
            BoardClocksSection(machineWide: machineWide).padding(.top, 10)

            SettingsSectionHeader(title: "Rollover", symbol: "arrow.uturn.forward").padding(.top, 10)
            SettingsCard {
                SettingsToggleRow(title: "Roll unfinished tasks to today", symbol: "arrow.uturn.forward",
                                  subtitle: "At the day's turn, a task planned for a past day and not done moves to today, in the same column. Not more than 14 days late.",
                                  isOn: setting(\.rollover))
                Divider().padding(.leading, 46)
                SettingsToggleRow(title: "Put them at the top of Today", symbol: "arrow.up.to.line", isOn: setting(\.rollToTop))
                Divider().padding(.leading, 46)
                SettingsToggleRow(title: "Roll recurring tasks too", symbol: "arrow.triangle.2.circlepath", isOn: setting(\.rollRecurring))
            }

            SettingsSectionHeader(title: "Timebox", symbol: "calendar.day.timeline.left").padding(.top, 10)
            SettingsCard {
                SettingsRow(title: "Snap to", symbol: "ruler") {
                    Picker("Snap to", selection: setting(\.snapMinutes)) {
                        ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) minutes").tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    .accessibilityLabel("Snap to")
                }
                Divider().padding(.leading, 46)
                SettingsRow(title: "The day shows from", symbol: "clock", subtitle: "An hour long at least; its end comes after its start.") {
                    HStack {
                        timePicker("The day starts at", \.dayStartsAt, in: BoardSettings.dayStartRange)
                        Text("to").foregroundStyle(.secondary).accessibilityHidden(true)
                        timePicker("The day ends at", \.dayEndsAt, in: BoardSettings.dayEndRange(start: settings.dayStartsAt))
                    }
                }
            }
            SettingsFootnote(text: "Your calendars show on the timebox as they are in the Calendar app, read only. Luna never changes an event.")

            SettingsSectionHeader(title: "Features", symbol: "switch.2").padding(.top, 10)
            SettingsCard {
                SettingsToggleRow(title: "Due dates", symbol: "flag", subtitle: "A date the result is due, apart from the day you work on it.", isOn: setting(\.dueDates))
                // No Priority switch: priority always leads, as the study's Priority page has it.
                Divider().padding(.leading, 46)
                SettingsToggleRow(title: "Templates", symbol: "square.on.square", isOn: setting(\.templates))
                Divider().padding(.leading, 46)
                SettingsToggleRow(title: "Suggestions from Apple Intelligence", symbol: "sparkles",
                                  subtitle: Self.suggestionsSubtitle,
                                  isOn: setting(\.aiSuggestions))
            }
            SettingsFootnote(text: "Quick capture is ⌃⌥Q from any app: type a task with #label @project =30m and a day in words.")

            BoardLabelsSection().padding(.top, 10)
        }
    }

    /// What the switch turns off: each one Apple Intelligence writes on the board.
    nonisolated static let suggestionsSubtitle = "Plan my day, estimates and acceptance criteria, on your Mac. Shown first, kept only when you say so."

    private func setWorkday(_ minutes: Int) {
        var s = store.board.settings
        s.workdayMinutes = minutes
        store.setSettings(s)
    }
}
