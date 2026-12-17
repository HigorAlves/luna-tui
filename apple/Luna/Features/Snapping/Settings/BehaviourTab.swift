import SwiftUI
import LunaDesign
import AppKit

/// Settings → Snapping → Behaviour: the permission everything needs, then
/// how snapping behaves — on or off, the gap, what a repeated shortcut does,
/// the footprint, portrait thirds — the app rules, and where a session's
/// terminal goes.
struct BehaviourTab: View {
    @Bindable var service: SnapService
    /// What the system says, read live unless a snapshot sets it.
    var granted: Bool? = nil
    var edgeTiling: Bool? = nil
    var running: @MainActor () -> [AppChoice] = { AppChoice.running() }
    var installed: @Sendable () async -> [AppChoice] = { await Task.detached { AppChoice.installed() }.value }
    /// Flipped to read the permission again: it is given in System Settings
    /// while this window is open, so a value read once would say "off" long
    /// after it is on.
    @State private var recheck = false

    private static let repeats: [ThemedSegment<RepeatBehaviour>] = RepeatBehaviour.allCases.map {
        ThemedSegment(id: $0, label: repeatLabel($0))
    }

    nonisolated static func repeatLabel(_ behaviour: RepeatBehaviour) -> String {
        switch behaviour {
        case .cycleSizes:  "Cycle sizes"
        case .nextDisplay: "Next display"
        }
    }

    /// What pressing a size's key again does, said with the Left Half's
    /// key as it is bound (`leftKey`), or of a shortcut with none bound.
    nonisolated static func repeatSummary(_ behaviour: RepeatBehaviour, leftKey: String?) -> String {
        switch (behaviour, leftKey) {
        case (.cycleSizes, let key?):
            "Press \(key) again and the window goes from a half to two thirds to a third."
        case (.nextDisplay, let key?):
            "Press \(key) again and the window goes to the display on the left, at the same size."
        case (.cycleSizes, nil):
            "Press a half's shortcut again and the window goes from a half to two thirds to a third."
        case (.nextDisplay, nil):
            "Press a half's shortcut again and the window goes to the display that way, at the same size."
        }
    }

    /// The editor's name in "Open terminal puts it beside": Off, an editor
    /// Luna knows, or the bundle ID of one it no longer offers.
    nonisolated static func editorName(_ bundleId: String?) -> String {
        guard let bundleId else { return "Off" }
        return SessionTiling.knownEditors.first { $0.bundleId == bundleId }?.name ?? bundleId
    }

    /// Off, then each editor Luna knows, then the chosen one if Luna no
    /// longer offers it, so the menu still shows what is set.
    nonisolated static func editors(keeping chosen: String?) -> [String?] {
        let known = SessionTiling.knownEditors.map(\.bundleId)
        let kept: [String?] = chosen.map { known.contains($0) ? [] : [$0] } ?? []
        return [nil] + known.map(Optional.some) + kept
    }

    /// A command's shortcut as it is bound now; nil with none.
    nonisolated static func key(_ id: SnapCommand.ID, in commands: [SnapCommand]) -> String? {
        commands.first { $0.id == id }?.shortcut?.display
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            permission
            snapping
            AppRulesSection(rules: $service.rules, cards: service.cards, displayNames: service.displayNames(),
                            running: running, installed: installed)
                .disabled(!service.isEnabled)
            sessions
        }
        .onAppear { recheck.toggle() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            recheck.toggle()
        }
    }

    // MARK: - Permission

    @ViewBuilder
    private var permission: some View {
        let isGranted = granted ?? service.hasPermission
        SettingsSectionHeader(title: "Permission", symbol: "lock.shield")
        SettingsCard {
            SettingsRow(title: "Accessibility", symbol: "accessibility") {
                HStack(spacing: 8) {
                    Label(isGranted ? "Granted" : "Not granted",
                          systemImage: isGranted ? "checkmark.circle.fill" : "xmark.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(isGranted ? Color.green : Color.orange)
                    if !isGranted {
                        SettingsAccentButton("Grant…") { service.requestPermission() }
                    }
                }
                .id(recheck)
            }
        }
        SettingsFootnote(text: isGranted
            ? "Luna can move windows."
            : "Luna needs Accessibility permission to move other apps' windows. macOS may ask you to quit and reopen Luna after granting it.")

        if edgeTiling ?? service.systemEdgeTilingEnabled {
            SettingsCard {
                SettingsRow(title: "macOS window tiling is on", symbol: "rectangle.split.2x1") {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            }
            .padding(.top, 4)
            SettingsFootnote(text: "macOS tiles windows when you drag them to a screen edge, and the notch is the top edge. Turn off “Drag windows to screen edges to tile” in System Settings › Desktop & Dock, or the two will fight.")
        }
    }

    // MARK: - Snapping

    @ViewBuilder
    private var snapping: some View {
        SettingsSectionHeader(title: "Snapping", symbol: "rectangle.split.2x2")
            .padding(.top, 14)
        SettingsCard {
            SettingsToggleRow(title: "Enable window snapping", symbol: "power", isOn: $service.isEnabled)
            Group {
                SettingsRow(title: "Gap around windows", symbol: "square.dashed") {
                    HStack(spacing: 6) {
                        Stepper(value: $service.padding, in: 0...40, step: 2) {
                            Text("\(Int(service.padding))")
                                .monospacedDigit()
                                .frame(width: 24, alignment: .trailing)
                        }
                        Text("points").foregroundStyle(.secondary)
                    }
                }
                SettingsRow(title: "Pressing a shortcut again", symbol: "repeat") {
                    ThemedSegments(segments: Self.repeats, selection: $service.repeatBehaviour)
                        .frame(width: 220)
                }
                SettingsToggleRow(title: "Show where the window lands", symbol: "rectangle.dashed",
                                  isOn: $service.showFootprint)
                SettingsToggleRow(title: "Thirds run top to bottom on portrait displays", symbol: "rectangle.portrait",
                                  isOn: $service.portraitThirds)
            }
            .disabled(!service.isEnabled)
        }
        SettingsFootnote(text: "\(Self.repeatSummary(service.repeatBehaviour, leftKey: Self.key(.left, in: service.commands))) The footprint shows where the window will land while the palette is open.")
    }

    // MARK: - Sessions

    @ViewBuilder
    private var sessions: some View {
        SettingsSectionHeader(title: "Sessions", symbol: "terminal")
            .padding(.top, 14)
        SettingsCard {
            SettingsRow(title: "Open terminal puts it beside", symbol: "rectangle.split.2x1") {
                Picker("Open terminal puts it beside", selection: $service.sessionEditor) {
                    Text(Self.editorName(nil)).tag(String?.none)
                    Divider()
                    ForEach(Self.editors(keeping: service.sessionEditor).dropFirst(), id: \.self) { id in
                        Text(Self.editorName(id)).tag(id)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
        SettingsFootnote(text: "Open terminal on a session puts its terminal on the right third and the editor on the left two thirds, once the terminal has come forward. Off, or with the editor not running, it opens as it always has.")
    }
}
