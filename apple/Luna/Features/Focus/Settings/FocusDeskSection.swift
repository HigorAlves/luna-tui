import SwiftUI
import LunaDesign

/// Settings → Focus, While focusing: the desk focus puts out and the apps it
/// hides until the break (`FocusDesk`). Direct build only — the App Store
/// build cannot move or hide another app's windows, and says so instead.
struct FocusDeskSection: View {
    @Binding var deskID: UUID?
    @Binding var hidden: [String]
    /// The saved desks, as the menu bar lists them.
    let desks: [DeskSummary]
    @Environment(SnapService.self) private var snap
    /// Tests hand in their own; else what the Snapping service says.
    var available: Bool? = nil
    private var isAvailable: Bool { available ?? snap.isAvailable }
    /// The apps Add offers: the ones running now, or a snapshot's own.
    var running: @MainActor () -> [AppChoice] = { AppChoice.running() }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "While focusing", symbol: "macwindow.on.rectangle")
                .padding(.top, 14)
            if isAvailable {
                SettingsCard {
                    SettingsRow(title: "Desk while focusing", symbol: "rectangle.3.group",
                                subtitle: desks.isEmpty ? "Save a desk first, from Desks in the menu bar." : nil) {
                        Picker("Desk while focusing", selection: selection) {
                            Text("None").tag(UUID?.none)
                            ForEach(desks) { Text($0.name).tag(UUID?.some($0.id)) }
                        }
                        .labelsHidden()
                        .frame(width: 140)
                        .disabled(desks.isEmpty)
                    }
                    SettingsRow(title: "Hide while focusing", symbol: "eye.slash") {
                        AppTokens(bundleIds: $hidden, running: running)
                            .frame(maxWidth: 300, alignment: .trailing)
                    }
                }
                SettingsFootnote(text: "When focus starts, Luna puts this desk out and hides these apps until your break. When you stop, Up next offers to put your windows back as they were.")
            } else {
                SettingsFootnote(text: "Putting a desk out and hiding apps while focusing need the direct download: the App Store build cannot move or hide other apps' windows.")
            }
        }
    }

    private var selection: Binding<UUID?> {
        Binding(get: { Self.selection(deskID, among: desks) }, set: { deskID = $0 })
    }

    /// The desk the picker shows: the chosen one while it is saved, None
    /// once it is deleted.
    nonisolated static func selection(_ id: UUID?, among desks: [DeskSummary]) -> UUID? {
        guard let id, desks.contains(where: { $0.id == id }) else { return nil }
        return id
    }
}
