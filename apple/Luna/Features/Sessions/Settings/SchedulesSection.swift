import SwiftUI
import LunaDesign
import AppKit

/// Settings → Sessions → Schedules (Labs: Session tools, GxAutomation pin
/// 43): runs Luna starts by itself because you scheduled them. Each row says
/// when, where, on what and whether it reuses its session; a firing skipped
/// while the Mac slept says so under it.
struct SchedulesSection: View {
    @Environment(ScheduledRuns.self) private var runs
    @State private var editing: SessionSchedule?

    private func fresh() -> SessionSchedule {
        SessionSchedule(prompt: "", folder: "", engine: AgentKind.claudeCode.rawValue, weekdays: SessionSchedule.weekdaysOnly, hour: 9, minute: 0)
    }

    var body: some View {
        SettingsSectionHeader(title: "Schedules", symbol: "calendar.badge.clock").padding(.top, 10)
        SettingsCard {
            ForEach(runs.all) { s in
                SettingsRow(title: SentMessages.firstLine(s.prompt), symbol: s.on ? "calendar.badge.clock" : "calendar",
                            subtitle: [SessionSchedule.summary(s), SessionSchedule.skippedLine(s)].compactMap { $0 }.joined(separator: "\n")) {
                    HStack(spacing: 6) {
                        Toggle("On", isOn: Binding(get: { s.on }, set: { var c = s; c.on = $0; runs.save(c) }))
                            .toggleStyle(.switch).controlSize(.small).labelsHidden()
                        Button("Edit…") { editing = s }.controlSize(.small)
                        Button(role: .destructive) { runs.remove(s.id) } label: { Image(systemName: "trash") }
                            .controlSize(.small).help("Delete this schedule")
                    }
                }
            }
            SettingsRow(title: runs.all.isEmpty ? "No schedules yet" : "Add another", symbol: "plus",
                        subtitle: runs.all.isEmpty ? "A prompt sent at set days and times, in a new session or the same one." : nil) {
                Button("New schedule…") { editing = fresh() }.controlSize(.small)
            }
        }
        .sheet(item: $editing) { s in
            ScheduleSheet(schedule: s, onSave: { runs.save($0); editing = nil }, onCancel: { editing = nil })
        }
        SettingsFootnote(text: "Luna starts these by itself, only because you set them here. A run missed while the Mac slept goes on waking within the hour; later than that it is skipped, and said on its row.")
    }
}

/// A schedule's sheet: the prompt, the folder, the engine, the days and the time, a new or the same session.
struct ScheduleSheet: View {
    @State var schedule: SessionSchedule

    let onSave: (SessionSchedule) -> Void
    let onCancel: () -> Void

    nonisolated static let dayLetters = ["S", "M", "T", "W", "T", "F", "S"]

    private var time: Binding<Date> {
        Binding(get: { Calendar.current.date(bySettingHour: schedule.hour, minute: schedule.minute, second: 0, of: Date()) ?? Date() },
                set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); schedule.hour = c.hour ?? 9; schedule.minute = c.minute ?? 0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(schedule.prompt.isEmpty ? "New schedule" : "Edit schedule").font(.system(size: 15, weight: .semibold))
            TextEditor(text: $schedule.prompt)
                .font(.system(size: 12)).frame(minHeight: 90).scrollContentBackground(.hidden).padding(6)
                .background(SettingsTheme.tile, in: .rect(cornerRadius: 8))
            HStack {
                Text(schedule.folder.isEmpty ? "No folder yet" : (schedule.folder as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Folder…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false; panel.canChooseDirectories = true
                    if panel.runModal() == .OK, let url = panel.url { schedule.folder = url.standardizedFileURL.path }
                }
                .controlSize(.small)
            }
            ThemedSegments(segments: SessionSchedule.engines.map { ThemedSegment(id: $0.rawValue, label: $0.displayName) },
                           selection: $schedule.engine)
            HStack(spacing: 4) {
                ForEach(1...7, id: \.self) { day in
                    let on = schedule.weekdays.contains(day)
                    Button(Self.dayLetters[day - 1]) {
                        if on { schedule.weekdays.removeAll { $0 == day } } else { schedule.weekdays.append(day) }
                    }
                    .buttonStyle(InspectorButtonStyle(tone: on ? .primary : .grey, height: 24))
                    .accessibilityLabel(Calendar.current.weekdaySymbols[day - 1])
                }
                Spacer()
                DatePicker("At", selection: time, displayedComponents: .hourAndMinute).labelsHidden()
            }
            Toggle("The same session each time", isOn: $schedule.sameSession).font(.system(size: 12))
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Save") { onSave(schedule) }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(schedule.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || schedule.folder.isEmpty
                              || schedule.weekdays.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
