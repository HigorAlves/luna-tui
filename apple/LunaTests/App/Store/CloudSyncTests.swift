import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// Luna syncs through the user's own iCloud only when all three agree: the
/// build carries the iCloud entitlement, the user left the switch on, and this
/// is not the test host. Anything else keeps the store on this Mac, and says why.
struct CloudSyncTests {

    @Test func syncsWhenEntitledOnAndNotTheTestHost() {
        #expect(CloudSync.mode(entitled: true, enabled: true, testHost: false)
                == .cloud(container: "iCloud.dev.higoralves.Luna"))
    }

    @Test func aBuildWithoutTheEntitlementStaysLocal() {
        #expect(CloudSync.mode(entitled: false, enabled: true, testHost: false) == .local(.notEntitled))
    }

    @Test func theSwitchOffStaysLocal() {
        #expect(CloudSync.mode(entitled: true, enabled: false, testHost: false) == .local(.turnedOff))
    }

    /// Tests run inside Luna.app, as the user: they must never reach the user's iCloud.
    @Test func theTestHostStaysLocalWhateverElseSays() {
        #expect(CloudSync.mode(entitled: true, enabled: true, testHost: true) == .local(.testHost))
        #expect(CloudSync.mode(entitled: false, enabled: false, testHost: true) == .local(.testHost))
    }

    /// The test host is unsigned and carries no entitlement.
    @Test func theTestHostIsNotEntitled() {
        #expect(CloudSync.entitled == false)
    }
}
