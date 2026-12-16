import Foundation
import Testing
@testable import LunaMachine

private final class Script: MachineTransport, @unchecked Sendable {
    var answers: [String: (Int, String)] = [:]
    private(set) var requests: [URLRequest] = []
    private let lock = NSLock()

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { requests.append(request) }
        let (status, body) = answers["\(request.httpMethod ?? "") \(request.url!.path())"] ?? (404, #"{"error":"not_found","message":"no"}"#)
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) { throw URLError(.unsupportedURL) }

    var client: MachineClient { MachineClient(transport: self, tokenPath: "/tmp/token", token: { "t" }) }
    var last: URLRequest { requests.last! }
    var sent: WireValue? { last.httpBody.flatMap { try? JSONDecoder().decode(WireValue.self, from: $0) } }
    var route: String { "\(last.httpMethod ?? "") \(last.url!.path())" }
}

private func list(_ json: String) throws -> GitHubAccountList { try JSONDecoder().decode(GitHubAccountList.self, from: Data(json.utf8)) }

private let two = #"{"accounts":[{"id":"c1","host":"github.com","login":"me","polledAt":"2026-12-01T10:00:00Z","error":null},{"id":"c2","host":"github.com","login":"me-work","polledAt":null,"error":"refused (401)"}],"owners":{"github.com/acme":"c2","github.com/gone":"c9"},"repos":{"github.com/acme/web":"c1","github.com/acme/old":"c9"}}"#

@Suite struct GitHubAccountListTests {
    @Test func theAccountsAndTheirPicksRead() throws {
        let l = try list(two)
        #expect(l.accounts.map(\.login) == ["me", "me-work"])
        #expect(l.owners == ["github.com/acme": "c2", "github.com/gone": "c9"] && l.repos["github.com/acme/web"] == "c1")
        #expect(l.account("c2")?.error == "refused (401)" && l.account("c3") == nil)
        // Odd shapes take nothing else with them.
        #expect(try list(#"{"accounts":[{"login":"no id"},{"id":"c1"}],"owners":[],"repos":{"a":1}}"#).accounts.map(\.id) == ["c1"])
    }

    @Test func aRepositoryGoesToItsPickThenItsOwnersThenTheOnlyOneAndNeverToAnother() throws {
        let l = try list(two)
        #expect(l.route("Acme/Web") == .account("c1"), "its own pick, whatever its case")
        #expect(l.route("acme/api") == .account("c2"), "its owner's")
        #expect(l.route("someone/else") == .notChosen)
        // A pick whose account left refuses: the next rule never stands in for it.
        #expect(l.route("acme/old") == .gone && l.route("gone/app") == .gone)
        #expect(try list(#"{"accounts":[{"id":"c1"}],"owners":{},"repos":{}}"#).route("a/b") == .account("c1"))
        #expect(try list(#"{"accounts":[{"id":"c1"}],"owners":{},"repos":{"github.com/a/b":"c9"}}"#).route("a/b") == .gone)
        #expect(try list(#"{"accounts":[],"owners":{},"repos":{}}"#).route("a/b") == .noAccounts)
        #expect(l.route("acme") == .notChosen, "not a repository")
    }

    @Test func accountsMixOnlyWhenThereAreTwo() throws {
        #expect(try list(two).isMixed)
        #expect(try !list(#"{"accounts":[{"id":"c1"}],"owners":{},"repos":{}}"#).isMixed)
    }
}

@Suite struct GitHubAccountWireTests {
    private func pr(_ extra: String) throws -> MachinePullRequest {
        try JSONDecoder().decode(MachinePullRequest.self, from: Data(#"{"repo":"acme/web","number":1,"title":"t","url":"https://github.com/acme/web/pull/1","author":"me","mine":true,"reviewRequested":false,"isDraft":false,"headRef":"h","baseRef":"main","fromFork":false,"reviewDecision":null,"mergeable":"MERGEABLE","mergeState":"CLEAN","checks":{"state":"none","passed":0,"total":0,"failed":[],"all":[]},"unresolvedThreads":0,"split":"mine","localPath":null,"task":null,"updatedAt":"x"\#(extra)}"#.utf8))
    }

    @Test func aPRNamesItsAccountSaysNoneIsChosenOrSaysNothing() throws {
        #expect(try pr(#","host":"github.com","account":"c1""#).account == .id("c1"))
        #expect(try pr(#","account":null"#).account == .notChosen)
        #expect(try pr("").account == .unsaid, "an older machine")
        #expect(try pr(#","account":{"odd":1}"#).account == .unsaid)
        // It comes back out as it came in.
        for p in [try pr(#","account":"c1""#), try pr(#","account":null"#), try pr("")] {
            #expect(try JSONDecoder().decode(MachinePullRequest.self, from: JSONEncoder().encode(p)).account == p.account)
        }
    }

    @Test func aListSaysHowEachAccountWent() throws {
        let s = try JSONDecoder().decode(PrSnapshot.self, from: Data(#"{"prs":[],"polledAt":"x","error":null,"accounts":[{"id":"c1","error":null,"polledAt":"x"},{"id":"c2","error":"401","polledAt":null}]}"#.utf8))
        #expect(s.accounts?.map(\.error) == [nil, "401"])
        #expect(try JSONDecoder().decode(PrSnapshot.self, from: Data(#"{"prs":[],"polledAt":null,"error":null}"#.utf8)).accounts == nil)
    }
}

@Suite struct GitHubCallsTests {
    private let script = Script()
    private let empty = #"{"accounts":[],"owners":{},"repos":{}}"#

    @Test func theAccountsAreReadAndPicked() async throws {
        script.answers["GET /github/accounts"] = (200, two)
        script.answers["PUT /github/accounts/owners/github.com/acme"] = (200, empty)
        script.answers["PUT /github/accounts/repos/github.com/acme/web"] = (200, empty)
        #expect(try await script.client.githubAccounts().accounts.count == 2)
        #expect(try await script.client.pickAccount("c1", owner: "acme").accounts.isEmpty)
        #expect(script.sent == .object(["account": "c1"]))
        _ = try await script.client.pickAccount(nil, repo: "acme/web")
        #expect(script.route == "PUT /github/accounts/repos/github.com/acme/web" && script.sent == .object(["account": .null]))
        await #expect(throws: MachineError.unsendable) { _ = try await script.client.pickAccount("c1", repo: "acme") }
    }

    @Test func whatIsPostedCarriesItsKey() async throws {
        script.answers["POST /github/prs/acme/web/4/comments"] = (201, #"{"id":"1","url":"https://github.com/c"}"#)
        script.answers["POST /github/prs/acme/web/4/threads/PRRT_x/replies"] = (201, #"{"id":"2","url":"u"}"#)
        script.answers["POST /github/prs/acme/web/4/checks/rerun"] = (202, #"{"rerun":["77"]}"#)
        let c = script.client
        #expect(try await c.comment(repo: "acme/web", number: 4, body: "hi", key: "k1").url == "https://github.com/c")
        #expect(script.last.value(forHTTPHeaderField: "Idempotency-Key") == "k1" && script.sent == .object(["body": "hi"]))
        _ = try await c.reply(repo: "acme/web", number: 4, thread: "PRRT_x", body: "done", key: "k2")
        #expect(script.last.value(forHTTPHeaderField: "Idempotency-Key") == "k2" && script.last.timeoutInterval == MachineClient.writeTimeout)
        #expect(try await c.rerunChecks(repo: "acme/web", number: 4, key: "k3") == ["77"])
        #expect(script.sent == .object([:]), "all the failed ones")
        _ = try await c.rerunChecks(repo: "acme/web", number: 4, runs: ["77"], key: "k4")
        // The machine takes a run's id as text alone.
        #expect(script.sent == .object(["runIds": .array(["77"])]))
    }

    @Test func aThreadIsResolvedAFileReadAndAPROpenedOrClonedByName() async throws {
        script.answers["POST /github/prs/acme/web/4/threads/PRRT_x/resolve"] = (200, #"{"resolved":true}"#)
        script.answers["GET /github/prs/acme/web/4/files/patch"] = (200, #"{"path":"src/a b.ts","previousPath":null,"patch":"@@ -1 +1 @@","truncated":false}"#)
        script.answers["POST /github/pr"] = (201, #"{"url":"https://github.com/acme/web/pull/9","number":9,"isDraft":false}"#)
        script.answers["POST /github/clone"] = (202, #"{"repo":"github.com/acme/web","cloning":true}"#)
        let c = script.client
        try await c.resolve(repo: "acme/web", number: 4, thread: "PRRT_x")
        #expect(script.sent == .object(["resolved": true]))
        #expect(try await c.patch(repo: "acme/web", number: 4, path: "src/a b.ts").patch == "@@ -1 +1 @@")
        #expect(script.last.url?.query() == "path=src/a%20b.ts")
        #expect(try await c.openPR(GitHubOpenPR(repo: "github.com/acme/web", branch: "b", title: "t"), key: "k7").number == 9)
        #expect(script.last.value(forHTTPHeaderField: "Idempotency-Key") == "k7", "asked again, it is the same one")
        #expect(try await c.openPR(GitHubOpenPR(repo: "github.com/acme/web", branch: "b", title: "t")).number == 9)
        #expect(script.last.value(forHTTPHeaderField: "Idempotency-Key") == nil)
        #expect(script.sent == .object(["repo": "github.com/acme/web", "branch": "b", "title": "t"]))
        try await c.clone(repo: "github.com/acme/web")
        #expect(script.sent == .object(["repo": "github.com/acme/web"]))
    }

    @Test func aWriteWithNoAccountIsRefusedByName() async throws {
        script.answers["POST /github/prs/acme/web/4/comments"] = (409, #"{"error":"no_account","message":"no GitHub account is chosen for acme/web"}"#)
        do { _ = try await script.client.comment(repo: "acme/web", number: 4, body: "hi", key: "k"); Issue.record("sent") }
        catch let error as MachineError { #expect(error.refusal == .noAccount) }
    }
}

private final class Counter: @unchecked Sendable {
    private var n = 0
    func next() -> String { n += 1; return "k\(n)" }
}

@Suite struct SendKeyTests {
    @Test func theSameWordsKeepTheirKeyAcrossRetriesAndOthersHaveTheirOwn() {
        let counter = Counter()
        var send = SendKey { counter.next() }
        let first = [send.key(for: "hello"), send.key(for: "hello"), send.key(for: "hello there")]
        #expect(first == ["k1", "k1", "k2"])
        // Posted: the same words again are another comment.
        send.sent()
        let second = [send.key(for: "hello there"), send.key(for: "hello there")]
        #expect(second == ["k3", "k3"])
    }

    @Test func oneThatMayHaveBeenSentIsSentAgainOnlyWhenAPersonSays() {
        let counter = Counter()
        let pending = MachineError.api(status: 409, code: "idempotency_pending", message: "m")
        var send = SendKey { counter.next() }
        _ = send.key(for: "a")
        send.failed(pending)
        #expect(send.mayBeThere)
        var key = send.key(for: "a")
        #expect(key == "k1")
        send.again()
        #expect(!send.mayBeThere)
        key = send.key(for: "a")
        #expect(key == "k2")
        // A refusal, or no answer in time: the same key again can't post twice, so it is only tried again.
        send.failed(.api(status: 409, code: "no_account", message: "m"))
        send.failed(.noAnswer)
        #expect(!send.mayBeThere)
        send.failed(pending)
        #expect(send.mayBeThere)
        // Other words are another comment, whatever became of the last.
        key = send.key(for: "b")
        #expect(!send.mayBeThere && key == "k3")
    }
}
