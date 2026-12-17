import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// Which account each repository goes to on the machine, and how an account's last read is worded.
@MainActor
struct MachineGitHubPicksTests {
    private func list(_ json: String) throws -> GitHubAccountList { try JSONDecoder().decode(GitHubAccountList.self, from: Data(json.utf8)) }

    @Test func aRepositorySaysWhichRuleGaveItItsAccount() throws {
        let two = try list(#"{"accounts":[{"id":"c1","login":"me"},{"id":"c2","login":"work"}],"owners":{"github.com/acme":"c2","github.com/old":"c9"},"repos":{"github.com/acme/web":"c1"}}"#)
        #expect(MachineRepoPick.of("Acme/Web", in: two) == .init(how: .picked, account: "c1"))
        #expect(MachineRepoPick.of("acme/api", in: two) == .init(how: .owner, account: "c2"))
        #expect(MachineRepoPick.of("x/y", in: two).asks && MachineRepoPick.of("old/y", in: two) == .init(how: .gone, account: nil))
        #expect(MachineRepoPick.of("x/y", in: try list(#"{"accounts":[{"id":"c1"}],"owners":{},"repos":{}}"#)) == .init(how: .only, account: "c1"))
        #expect(MachineRepoPick.repositories(pulls: ["acme/api", "Acme/API"], list: two)
                == ["acme/api", "acme/web"])
        #expect(MachineRepoPick.owners(["acme/api", "me/dot"], list: two) == ["acme", "me", "old"])
    }

    @Test func anAccountsPillSaysHowOldItsLastReadIs() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(MachineGitHubAccounts.pill(MachineReader(id: "a", login: "a", error: nil, readAt: now - 120), now: now) == .init(text: "Read 2m ago", tone: .ok))
        #expect(MachineGitHubAccounts.pill(MachineReader(id: "a", login: "a", error: "401", readAt: now - 7200), now: now) == .init(text: "Read 2h ago", tone: .failed))
        #expect(MachineGitHubAccounts.pill(MachineReader(id: "a", login: "a", error: "401", readAt: nil), now: now) == .init(text: "Can't be read", tone: .failed))
        #expect(MachineGitHubAccounts.pill(MachineReader(id: "a", login: "a", error: nil, readAt: nil), now: now) == .init(text: "Not read yet", tone: .quiet))
    }
}
