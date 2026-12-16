import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Every synced record names the device that wrote it, so two Macs (or a Mac
/// and an iPhone) never edit the same row.
struct DeviceIdentityTests {

    private func scratchDefaults() -> (UserDefaults, String) {
        let name = "DeviceIdentityTests-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    @Test func theIdIsMadeOnceAndKept() {
        let (defaults, name) = scratchDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let first = DeviceIdentity(defaults: defaults).id
        #expect(UUID(uuidString: first) != nil)
        #expect(DeviceIdentity(defaults: defaults).id == first)
        #expect(defaults.string(forKey: Preference.deviceId.rawValue) == first)
    }

    @Test func theSharedIdIsStableWithinTheProcess() {
        #expect(DeviceIdentity.current.id == DeviceIdentity.current.id)
    }

    /// The test host runs as Luna.app: its defaults are the user's own.
    @Test func theTestHostNeverWritesTheUsersDefaults() {
        let before = UserDefaults.standard.string(forKey: Preference.deviceId.rawValue)
        _ = DeviceIdentity().id
        _ = DeviceIdentity.current.id
        #expect(UserDefaults.standard.string(forKey: Preference.deviceId.rawValue) == before)
    }
}
