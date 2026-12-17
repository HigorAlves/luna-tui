import SwiftUI
import LunaDesign

/// Autopilot for this session (Labs: Session tools), as GxAutomation draws
/// it: the switch, its three rules, what it never does, and what it did so
/// far. Its answers go through `HookServer.decide` (`Autopilot`); off, every
/// request asks you as always.
struct AutopilotSheet: View {
    @Binding var settings: Autopilot.Settings
    let log: Autopilot.Log

    nonisolated static let never = "Never pushes, merges, runs gh or rm -rf, installs from the network, edits, or touches anything outside its folder."

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Toggle(isOn: $settings.on) {
                Text("Autopilot for this session").font(.system(size: 13, weight: .semibold))
            }
            .toggleStyle(AccentSwitchStyle())
            rule("Allow reads, searches and tests in its folder", \.allowWork)
            rule("Deny anything outside its folder", \.denyOutside)
            rule("Answer questions with the recommended option", \.answerQuestions)
            Text("\(Self.never) Logged: \(log.line).")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 330, alignment: .leading)
    }

    private func rule(_ title: String, _ key: WritableKeyPath<Autopilot.Settings, Bool>) -> some View {
        Button { settings[keyPath: key].toggle() } label: {
            HStack(spacing: 8) {
                FilterCheckbox(on: settings[keyPath: key])
                Text(title).font(.system(size: 12))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!settings.on)
        .opacity(settings.on ? 1 : 0.5)
    }
}
