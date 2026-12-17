import Foundation
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// `integrations.teams` and `.jira` off (Labs): the engine is as if
/// never set up, its credentials kept; on again, it is set up as before.
@MainActor
struct IntegrationFlagTests {
    /// A switch a test flips, read the way the live flag is: at every call.
    final class Switch { var on: Bool; init(_ on: Bool) { self.on = on } }

    @Test func teamsOffIsNotSetUpAndShowsNoTab() async {
        let flag = Switch(false)
        let teams = TeamsInbox(defaults: nil, live: false, enabled: { flag.on })
        teams.preview(state: .connected, signedIn: true)
        #expect(!teams.isSetUp)
        #expect(!teams.showsTab)
        await #expect(throws: TeamsError.self) { _ = try await teams.currentToken() }

        flag.on = true
        #expect(teams.isSetUp && teams.showsTab)
    }

    /// A sign-in Microsoft refused shows the tab to say why, but never with the flag off.
    @Test func teamsRefusedSignInStaysHiddenWhileOff() {
        let flag = Switch(false)
        let teams = TeamsInbox(defaults: nil, live: false, enabled: { flag.on })
        teams.preview(state: .failed("Sign in again"), signedIn: false)
        #expect(InboxTeams.shows(signedIn: false, state: teams.state, hasAccount: true))
        #expect(!teams.showsTab)
    }
}
