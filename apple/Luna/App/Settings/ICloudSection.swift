import SwiftUI
import CloudKit
import LunaDesign

/// What Settings says about iCloud: the switch alone doesn't decide it — the
/// build must carry the entitlement, and the Mac must be signed in.
enum ICloudStatus {
    static func text(for mode: CloudSync.Mode, account: CKAccountStatus?) -> String {
        switch mode {
        case .local(.turnedOff):
            "Off — this Mac keeps its data to itself"
        case .local(.notEntitled), .local(.testHost):
            "This build can't use iCloud yet"
        case .cloud:
            switch account {
            case .noAccount, .restricted, .temporarilyUnavailable:
                "Sign in to iCloud in System Settings to sync"
            default:
                "On — syncing with your iCloud"
            }
        }
    }

    /// What syncs: every record in `LunaStore` (`LunaSchemaCurrent.models`),
    /// named as the user knows it. A new model there is a new line here.
    static let footnote = "In your own iCloud's private database, for your other Macs and devices: your focus history; the board (its tasks with their comments and runs, projects, labels, templates and settings); your saved desks; the writing coach's counts by rule, and one short sentence of yours per rule when Keep short examples is on; and the chats of the sessions Luna ran. Off, all of it stays on this Mac."

    /// The Mac's iCloud account, or nil when this build may not ask:
    /// `CKContainer` traps without the entitlement.
    static func account(entitled: Bool = CloudSync.entitled) async -> CKAccountStatus? {
        guard entitled else { return nil }
        return try? await CKContainer(identifier: CloudSync.container).accountStatus()
    }
}

/// Settings → General → iCloud: one switch, a status line, a footnote.
struct ICloudSection: View {
    @Binding var isOn: Bool
    let entitled: Bool
    let testHost: Bool
    @State private var account: CKAccountStatus?

    init(isOn: Binding<Bool>, entitled: Bool = CloudSync.entitled, testHost: Bool = HookServer.isTestHost,
         account: CKAccountStatus? = nil) {
        _isOn = isOn
        self.entitled = entitled
        self.testHost = testHost
        _account = State(initialValue: account)
    }

    private var status: String {
        ICloudStatus.text(for: CloudSync.mode(entitled: entitled, enabled: isOn, testHost: testHost), account: account)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsSectionHeader(title: "iCloud", symbol: "icloud")
                .padding(.top, 14)
            SettingsCard {
                // A switch that can't do anything yet is shown off and not
                // offered: drawn on, it read as syncing. The saved choice stays.
                SettingsToggleRow(title: "Sync with iCloud", symbol: "arrow.triangle.2.circlepath.icloud",
                                  subtitle: status, isOn: entitled ? $isOn : .constant(false))
                    .disabled(!entitled)
            }
            SettingsFootnote(text: ICloudStatus.footnote)
        }
        // Asked of the process's own entitlement, never `entitled`, which a
        // preview may set: without it `CKContainer` traps.
        .task(id: isOn) { if let fresh = await ICloudStatus.account() { account = fresh } }
    }
}
