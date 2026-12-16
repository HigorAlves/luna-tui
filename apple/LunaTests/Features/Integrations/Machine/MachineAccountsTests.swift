import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

private func accounts(_ accounts: [(id: String, login: String?)], owners: String = "{}", repos: String = "{}") -> String {
    let rows = accounts.map { #"{"id":"\#($0.id)","host":"github.com","login":\#($0.login.map { "\"\($0)\"" } ?? "null"),"polledAt":"2026-11-27T10:00:00Z","error":null}"# }
    return #"{"accounts":[\#(rows.joined(separator: ","))],"owners":\#(owners),"repos":\#(repos)}"#
}

private func decoded(_ json: String) throws -> GitHubAccountList { try JSONDecoder().decode(GitHubAccountList.self, from: Data(json.utf8)) }

private func pr(_ n: Int = 28, repo: String = "acme/web", author: String = "me", mine: Bool = true, asked: Bool = false, account: String?) -> String {
    #"{"repo":"\#(repo)","number":\#(n),"title":"PR","url":"https://github.com/\#(repo)/pull/\#(n)","author":"\#(author)","mine":\#(mine),"reviewRequested":\#(asked),"isDraft":false,"headRef":"f","baseRef":"main","fromFork":false,"reviewDecision":null,"mergeable":"MERGEABLE","mergeState":"CLEAN","checks":{"state":"success","passed":1,"total":1,"failed":[],"all":[]},"unresolvedThreads":0,"split":"mine","localPath":null,"task":null,"updatedAt":"2026-11-27T10:00:00Z","headSha":"abc"\#(account.map { #","account":\#($0)"# } ?? "")}"#
}

private func snapshot(_ prs: [String], accounts: String = "[]") -> String {
    #"{"prs":[\#(prs.joined(separator: ","))],"polledAt":"2026-11-27T10:01:00Z","error":null,"accounts":\#(accounts)}"#
}

/// Several GitHub accounts on the machine: which reads a PR, who a write goes as, and one failing.
@MainActor
@Suite(.serialized)
struct MachineAccountsTests {
    private let machine = FakeMachine()
    private let fake = FakeHost()

    private func wire(_ json: String) throws -> MachinePullRequest { try JSONDecoder().decode(MachinePullRequest.self, from: Data(json.utf8)) }
    private func facts(_ json: String) throws -> MachinePullFacts { MachineGitHub.facts(try wire(json)) }

    // MARK: A PR

    @Test func aPRCarriesItsAccountItsHeadAndWhoseItIs() throws {
        #expect(try facts(pr(account: #""c1""#)).account == .id("c1"))
        #expect(try facts(pr(account: "null")).account == .notChosen)
        #expect(try facts(pr(account: nil)).account == .unsaid)
        #expect(try facts(pr(account: nil)).head == "abc")
    }

    /// Your own PR in a repository read as your other account, which is asked to review it.
    @Test func whoseAPRIsIsItsAccountsWordNotItsAuthors() throws {
        let list = try JSONDecoder().decode(PrSnapshot.self, from: Data(snapshot([
            pr(1, account: #""c1""#), pr(2, repo: "work/api", mine: false, asked: true, account: #""c2""#)]).utf8))
        let pulls = GitInbox.pulls(MachineGitHub.snapshot(list))
        #expect(pulls.map(\.mine) == [true, false])
        #expect(pulls.map(\.reviewRequested) == [false, true])
    }

    // MARK: Who a write goes as

    private func writer(_ json: String, _ list: GitHubAccountList?) throws -> MachineWriter {
        let p = try #require(MachineGitHub.pullRequest(try wire(json)))
        return MachineGitHub.writer(p, in: list)
    }

    @Test func aWriteGoesAsItsRepositorysAccountOrIsRefused() throws {
        let two = try decoded(accounts([("c1", "me"), ("c2", "me-work")], owners: #"{"github.com/acme":"c2"}"#, repos: #"{"github.com/acme/old":"c9"}"#))
        #expect(try writer(pr(account: #""c2""#), two) == .login("me-work"))
        #expect(try writer(pr(repo: "else/where", account: "null"), two) == .refused("no GitHub account is chosen for else/where: choose one in Settings → Integrations → GitHub"))
        #expect(try writer(pr(repo: "acme/old", account: "null"), two) == .refused("the account chosen for acme/old is not connected any more: choose another one in Settings → Integrations → GitHub"))
        // Chosen since the PR was read: the machine sends it as the choice.
        #expect(try writer(pr(account: #""c1""#), two) == .login("me-work"))
        // One account, and one whose login GitHub hasn't said.
        #expect(try writer(pr(account: #""c1""#), try decoded(accounts([("c1", "me")]))) == .login("me"))
        #expect(try writer(pr(account: #""c1""#), try decoded(accounts([("c1", nil)]))) == .unsaid)
        #expect(try writer(pr(account: "null"), try decoded(accounts([]))) == .refused("no GitHub account is connected: add one in Settings → Integrations → GitHub"))
    }

    @Test func anOlderMachineWritesAsItsOneSignInAndARepositoryWithNoneIsStillRefused() throws {
        #expect(try writer(pr(account: nil), nil) == .unsaid)
        #expect(try writer(pr(account: "null"), nil).isRefused)
    }

    // MARK: The domain

    private func connection() -> MachineConnection {
        machine.answer("GET /health", 200, #"{"ok":true}"#)
        machine.answer("GET /tasks", 200, "[]")
        machine.answer("GET /github/prs", 200, snapshot([pr(account: #""c1""#), pr(2, repo: "work/api", mine: false, asked: true, account: #""c2""#)],
                                                        accounts: #"[{"id":"c1","error":null,"polledAt":"2026-11-27T10:01:00Z"},{"id":"c2","error":"GitHub refused the token (401)","polledAt":"2026-11-27T09:01:00Z"}]"#))
        machine.answer("GET /github/prs/all", 200, snapshot([]))
        machine.answer("GET /github/accounts", 200, accounts([("c1", "me"), ("c2", "me-work")]))
        return MachineConnection(client: MachineClient(transport: machine, tokenPath: "/tmp/t", token: fake.token), isTestHost: false, host: fake.host, running: { [$0.github] },
                                 pause: { _ in await Task.yield() })
    }

    private func live(_ c: MachineConnection) async {
        c.configurationChanged()
        await eventually("live") { c.github.status == .live && c.github.accounts != nil }
    }

    private func stop(_ c: MachineConnection) {
        fake.on = false
        c.configurationChanged()
    }

    @Test func oneAccountFailingSaysSoAndTheOthersCarryOn() async {
        let c = connection()
        await live(c)
        #expect(c.github.readers.map(\.name) == ["me", "me-work"])
        #expect(c.github.readers.map(\.error) == [nil, "GitHub refused the token (401)"])
        #expect(c.github.readers.map(\.readAt) == [MachineGitHub.date("2026-11-27T10:01:00Z"), MachineGitHub.date("2026-11-27T09:01:00Z")])
        #expect(c.github.readers.map(\.pulls) == [1, 1])
        #expect(c.github.isMixed)
        #expect(fake.inboxes.last?.error == nil, "the poll as a whole went well")
        stop(c)
        #expect(c.github.accounts == nil && c.github.readers.isEmpty && !c.github.isMixed, "off is as if never set up")
    }

    @Test func anOlderMachineHasNoAccountsToSay() async {
        let c = connection()
        machine.answer("GET /github/accounts", 404, #"{"error":"not_found","message":"no"}"#)
        c.configurationChanged()
        await eventually("live") { c.github.status == .live }
        #expect(c.github.accounts == nil && !c.github.isMixed)
        stop(c)
    }

    @Test func aPickIsSentAndAnsweredWithWhatItLeft() async {
        let c = connection()
        await live(c)
        machine.answer("PUT /github/accounts/owners/github.com/work", 200, accounts([("c1", "me"), ("c2", "me-work")], owners: #"{"github.com/work":"c2"}"#))
        #expect(await c.github.pick("c2", owner: "work") == nil)
        #expect(machine.body("PUT /github/accounts/owners/github.com/work") == ["account": "c2"])
        #expect(c.github.accounts?.owners == ["github.com/work": "c2"])
        // A refusal is the machine's words, and what is held stays.
        machine.answer("PUT /github/accounts/repos/github.com/work/api", 404, #"{"error":"not_found","message":"no GitHub account by the id \"c7\""}"#)
        #expect(await c.github.pick("c7", repo: "work/api") == #"no GitHub account by the id "c7""#)
        #expect(c.github.accounts?.owners == ["github.com/work": "c2"])
        stop(c)
    }

    @Test func aCredentialThatChangesOrAnAccountNotHeardOfReadsThemAgain() async {
        let c = connection()
        await live(c)
        machine.answer("GET /github/accounts", 200, accounts([("c1", "me")]))
        machine.send("credentials.changed", #"{"type":"credentials.changed","id":"c2"}"#)
        await eventually("read again") { c.github.accounts?.accounts.count == 1 }
        machine.answer("GET /github/accounts", 200, accounts([("c1", "me"), ("c3", "new")]))
        machine.send("github.prs", #"{"type":"github.prs","snapshot":\#(snapshot([pr(account: #""c1""#)], accounts: #"[{"id":"c1","error":null,"polledAt":null},{"id":"c3","error":null,"polledAt":null}]"#).replacingOccurrences(of: "10:01", with: "10:05"))}"#)
        await eventually("the new one") { c.github.accounts?.account("c3") != nil }
        let reads = machine.count("GET /github/accounts")
        machine.send("ping")
        machine.send("ping")
        #expect(machine.count("GET /github/accounts") == reads, "never polled")
        stop(c)
    }
}
