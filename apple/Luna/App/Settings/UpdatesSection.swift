import SwiftUI
import LunaDesign

/// What Settings → General → Updates says, in both builds so tests can ask
/// either one; only the direct build shows the section.
enum UpdatesStatus {
    /// `running`: Sparkle was started. A release build without the update
    /// key (`Updater.pendingPublicKey`) has none, and can't update itself.
    nonisolated static func footnote(mode: UpdaterMode, channel: UpdateChannel, running: Bool = true) -> String {
        switch mode {
        case .on where !running:
            "This build can't update itself: it was built without Luna's update key. Download the latest from Luna's site."
        case .on:
            "Luna checks this site once a day for a new \(channel == .beta ? "beta" : "version"), and asks before installing it."
        case .off(.debugBuild):
            "Updates are off in development builds. Use a release build to try them."
        case .off(.testHost):
            "Updates are off while tests run."
        }
    }

    /// "0.2.0-beta.1 (65) · Beta": the channel follows the version, with no switch.
    nonisolated static func versionLabel(_ version: AppVersion) -> String {
        "\(version.label) · \(version.channel.label)"
    }
}

#if !APPSTORE
/// Settings → General → Updates: the version and its channel, the automatic
/// check (Sparkle's own setting), and a check now.
struct UpdatesSection: View {
    @Environment(Updater.self) private var updater
    private let version = AppVersion.current

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Updates", symbol: UpdateMenu.symbol)
                .padding(.top, 14)
            SettingsCard {
                SettingsRow(title: "Version", symbol: "info.circle") {
                    Text(UpdatesStatus.versionLabel(version))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                // No updater (development build, test host, key not yet set):
                // nothing to switch, so the switch is not offered.
                SettingsToggleRow(title: "Check automatically", symbol: "clock.arrow.circlepath",
                                  isOn: Binding(get: { updater.checksAutomatically },
                                                set: { updater.checksAutomatically = $0 }))
                    .disabled(updater.mode != .on || updater.controller == nil)
                SettingsRow(title: UpdateMenu.title, symbol: UpdateMenu.symbol) {
                    SettingsAccentButton("Check Now") { updater.checkForUpdates() }
                        .disabled(!updater.canCheck)
                }
            }
            SettingsFootnote(text: UpdatesStatus.footnote(mode: updater.mode, channel: version.channel, running: updater.controller != nil))
        }
    }
}
#endif
