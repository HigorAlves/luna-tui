import Testing
import Foundation
@testable import Luna

struct MachineBoardLocalTests {
    /// A source this build no longer has costs one entry, never the whole dictionary.
    @Test func anUnknownSourceDropsOneEntryNotTheDictionary() throws {
        let kept = UUID(), gone = UUID()
        let json = #"{"made":["\#(kept.uuidString)","jira","\#(gone.uuidString)","retired"]}"#
        let local = try JSONDecoder().decode(MachineBoardLocal.self, from: Data(json.utf8))
        #expect(local.made == [kept: .jira])
    }

    @Test func aKnownSourceRoundTrips() throws {
        var local = MachineBoardLocal()
        let id = UUID()
        local.made[id] = .github
        let back = try JSONDecoder().decode(MachineBoardLocal.self, from: JSONEncoder().encode(local))
        #expect(back.made == [id: .github])
    }
}
