import Testing
import Foundation
import CloudKit
import SwiftData
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Settings → General → iCloud: one switch, on by default, and a line saying
/// what is actually happening — which depends on the build and the account
/// as much as on the switch.
@MainActor
@Suite(.serialized)
struct ICloudStatusTests {

    // MARK: - The status line

    @Test func syncingWithAnAccount() {
        #expect(ICloudStatus.text(for: .cloud(container: CloudSync.container), account: .available)
                == "On — syncing with your iCloud")
    }

    @Test func turnedOff() {
        #expect(ICloudStatus.text(for: .local(.turnedOff), account: .available)
                == "Off — this Mac keeps its data to itself")
    }

    @Test func onWithNoAccount() {
        for account in [CKAccountStatus.noAccount, .restricted, .temporarilyUnavailable] {
            #expect(ICloudStatus.text(for: .cloud(container: CloudSync.container), account: account)
                    == "Sign in to iCloud in System Settings to sync")
        }
    }

    /// Until the account answers, the switch's word stands.
    @Test func onBeforeTheAccountAnswers() {
        #expect(ICloudStatus.text(for: .cloud(container: CloudSync.container), account: nil)
                == "On — syncing with your iCloud")
    }

    @Test func aBuildWithoutTheEntitlement() {
        #expect(ICloudStatus.text(for: .local(.notEntitled), account: nil) == "This build can't use iCloud yet")
        #expect(ICloudStatus.text(for: .local(.testHost), account: nil) == "This build can't use iCloud yet")
    }

    /// Never asked of CloudKit without the entitlement: `CKContainer` traps.
    @Test func noAccountIsAskedForWithoutTheEntitlement() async {
        #expect(await ICloudStatus.account(entitled: false) == nil)
    }

    // MARK: - The switch

    @Test func theSwitchIsOnUntilTurnedOff() {
        let name = "ICloudStatusTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(CloudSync.enabled(in: defaults))
        defaults.set(false, forKey: Preference.iCloudSync.rawValue)
        #expect(!CloudSync.enabled(in: defaults))
    }

    /// The test host's store never changes: whatever the switch says, it is local.
    @Test func theSwitchLeavesTheTestHostsStoreAlone() {
        let state = IslandState.shared
        let before = LunaStore.shared
        let saved = state.iCloudSync
        defer { state.iCloudSync = saved }
        state.iCloudSync.toggle()
        state.iCloudSync.toggle()
        #expect(LunaStore.shared === before)
        #expect(!LunaStore.reopen(mode: .local(.testHost)), "already in that mode")
    }

    /// A store made for the switch in the test host is in memory still.
    @Test func aReopenedStoreInTheTestHostIsInMemory() {
        let store = LunaStore.make(mode: .local(.turnedOff))
        #expect(store.inMemory)
        #expect(store.mode == .local(.turnedOff))
    }

    /// Off keeps the data on this Mac: the store reopened local is the same
    /// file, and the chart reads it again without a relaunch.
    @Test func theHistoryReadsTheReopenedStore() throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ICloudStatusTests-\(UUID().uuidString)/Luna.store")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let synced = try LunaStore(mode: .local(.notEntitled), url: url)
        let history = FocusHistory(context: synced.mainContext, device: "mac")
        history.record(minutes: 25, on: "2026-01-01", at: .now)

        let local = LunaStore.open(mode: .local(.turnedOff), url: url)
        let other = ModelContext(local.container)
        other.insert(FocusSessionRecord(deviceId: "mac", day: "2026-01-02", minutes: 10))
        try other.save()
        history.rebind(to: local.mainContext)

        #expect(history.context === local.mainContext)
        #expect(history.store.days.map(\.minutes) == [25, 10])
    }
}
