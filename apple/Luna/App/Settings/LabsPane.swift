import SwiftUI
import LunaDesign

/// Settings → Labs: the feature flags, one section per group. Shown only
/// once ten taps on About's logo unlocked it (`FeatureFlags.labsUnlocked`).
struct LabsPane: View {
    @Bindable var flags: FeatureFlags = .shared
    /// Labs hidden again: the window goes back to About.
    var onHide: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsFootnote(text: "Work that ships switched off. Off, Luna acts as if the feature isn't set up: it is hidden and nothing is read or sent for it.")
                .padding(.bottom, 4)

            ForEach(FeatureFlag.Group.allCases.filter { !$0.flags.isEmpty }, id: \.self) { group in
                SettingsSectionHeader(title: group.title)
                SettingsCard {
                    ForEach(group.flags) { flagRow($0) }
                }
                .padding(.bottom, 6)
            }

            SettingsCard {
                SettingsRow(title: "Reset to defaults",
                            symbol: "arrow.counterclockwise",
                            subtitle: resetSubtitle) {
                    Button("Reset") { flags.reset() }
                        .disabled(flags.changedCount == 0)
                }
                SettingsRow(title: "Hide Labs",
                            symbol: "eye.slash",
                            subtitle: "Ten taps on About's logo bring it back. Flags keep what they're set to.") {
                    Button("Hide") {
                        flags.hideLabs()
                        onHide()
                    }
                }
            }
        }
    }

    private var resetSubtitle: String {
        switch flags.changedCount {
        case 0:  "Every flag is at its default."
        case 1:  "1 flag differs from its default."
        case let n: "\(n) flags differ from their default."
        }
    }

    private func flagRow(_ flag: FeatureFlag) -> some View {
        SettingsRow(title: flag.title, subtitle: flag.summary) {
            HStack(spacing: 10) {
                Text(flag.rawValue)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
                Toggle(flag.title, isOn: Binding(get: { flags.isOn(flag) }, set: { flags.set(flag, on: $0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(SettingsTheme.accent)
            }
        }
    }
}
