import SwiftUI
import LunaDesign
import LunaCore

/// Settings → Integrations → Island: what the closed island rests on, and
/// which integrations Home's Up next hears from.
struct IslandPane: View {
    @Bindable var state: IslandState
    /// True when the integration's key is saved.
    var isConfigured: (Integration) -> Bool
    /// Opens another pane, to set an integration up.
    var open: (SettingsPane) -> Void

    /// GitHub has its own tab and always counts, so it is not listed here;
    /// an integration its Labs flag hides isn't either.
    private var listed: [Integration] { Integration.shown().filter { $0 != .github } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "Closed island", symbol: "capsule.tophalf.filled")
            SettingsCard {
                SettingsRow(title: "At rest", symbol: "moon.zzz",
                            subtitle: "What the right side shows when nothing needs saying.") {
                    Picker("At rest", selection: $state.restItem) {
                        ForEach(IslandRestItem.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                }
            }
            SettingsFootnote(text: "Otherwise the right side says one thing at a time: an approval or question first, then an error or the plan limit, focus, a meeting within ten minutes, a session working, one that finished, and a plan nearly used up.")

            if !listed.isEmpty {
                SettingsSectionHeader(title: "Up next", symbol: "list.bullet.rectangle").padding(.top, 10)
                SettingsCard {
                    ForEach(listed, id: \.self) { row($0) }
                }
                SettingsFootnote(text: "Home's Up next mentions an integration you follow when it has news: money earned today, a deploy running or just failed, mail that bounced. GitHub has its own tab and always counts. Keys stay in your Keychain.")
            }
        }
    }

    private func row(_ i: Integration) -> some View {
        let ready = isConfigured(i)
        return HStack(spacing: 12) {
            LogoTile(asset: i.logoAsset)
            VStack(alignment: .leading, spacing: 2) {
                Text(i.displayName).font(.system(size: 13, weight: .medium))
                HStack(spacing: 5) {
                    Circle().fill(ready ? Color.green : Color.orange).frame(width: 6, height: 6)
                    Text(ready ? "Connected" : "Needs its key").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 12)
            if !ready {
                Button("Set Up…") { open(SettingsPane(integration: i)) }.controlSize(.small)
            }
            Toggle("Follow \(i.displayName)", isOn: Binding(
                get: { state.activeIntegrations.contains(i.agentId) },
                set: { _ in state.toggleIntegration(i.agentId) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(SettingsTheme.accent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(minHeight: 52)
        .accessibilityElement(children: .contain)
    }
}
