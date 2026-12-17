import AppKit
import LunaDesign
import SwiftUI

/// The one "Connect a Harness" state: every screen that is the Luna machine's says it with this view. Centered, it is
/// the full page (`HarnessUnavailablePage`, worded for no Harness yet) with Connect a Harness; as a row, in Settings, one
/// line and Set up. Both go to Settings → Integrations → Machine. Luna never shows a local copy in its place.
struct MachineConnectCard: View {
    enum Layout { case centered, row }

    /// What the screen is, as a subject: "The board", "Pull requests", "Slack", "Jira", "The Harness's views".
    var subject: String
    /// A plural subject takes "are".
    var plural = false
    var layout = Layout.centered
    /// The board's screens also offer the old local board's export, once (`LegacyBoardExport`); it is never changed.
    var offersBoardExport = false
    var open: (() -> Void)?
    @Environment(IslandState.self) private var island
    private var action: () -> Void { open ?? { island.openSettings(at: .machine) } }
    @State private var exported: URL?
    @State private var problem: String?
    @State private var old = 0

    nonisolated static let title = "Connect a Harness"
    nonisolated static let button = "Set up ›"

    nonisolated static func line(_ subject: String, plural: Bool = false) -> String {
        "\(subject) \(plural ? "are" : "is") the Harness's. Set its address and token, and Luna shows what it keeps. Sessions, focus and the calendar work without it."
    }

    var body: some View {
        switch layout {
        case .centered: centered
        case .row: row
        }
    }

    /// The full page (`HarnessUnavailablePage`), worded for no Harness yet; the board's screens add the export.
    private var centered: some View {
        HarnessUnavailablePage(page: HarnessUnavailable.page(.notSetUp, subject: .init(name: subject, plural: plural),
                                                             facts: .init(isSetUp: false, connection: .off)),
                               tryAgain: {}, openSettings: action) {
            if offersBoardExport, old > 0 { exportOffer }
        }
        .task { if offersBoardExport, !HookServer.isTestHost { old = LegacyBoardExport.tickets(in: LunaStore.shared.mainContext) } }
    }

    private var row: some View {
        SettingsCard {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.title).font(.system(size: 12.5, weight: .semibold))
                    Text(Self.line(subject, plural: plural)).font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button(Self.button, action: action).buttonStyle(InspectorButtonStyle(tone: .primary))
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
    }

    private var exportOffer: some View {
        VStack(spacing: 4) {
            if let exported {
                Button("Show the export") { NSWorkspace.shared.activateFileViewerSelecting([exported]) }
                    .buttonStyle(.plain).foregroundStyle(SettingsTheme.accent)
            } else {
                Button("Export my old board") { export() }.buttonStyle(.plain).foregroundStyle(SettingsTheme.accent)
            }
            Text(problem ?? "\(old) ticket\(old == 1 ? "" : "s") from before the Harness, written out as they were saved. They stay where they are.")
                .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
        }
        .padding(.top, 8)
    }

    private func export() {
        do {
            exported = try LegacyBoardExport.write(from: LunaStore.shared.mainContext)
            problem = nil
        } catch {
            problem = "Your old board couldn't be exported: \(error.localizedDescription)"
        }
    }
}
