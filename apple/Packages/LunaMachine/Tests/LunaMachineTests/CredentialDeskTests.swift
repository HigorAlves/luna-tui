import Foundation
import Testing
@testable import LunaMachine

/// The machine's credentials, kept as it would: a list, what a test of each comes to, and what went out.
private final class Vault: MachineTransport, @unchecked Sendable {
    struct Kept {
        var id: String
        var kind = "slack"
        var last4: String? = "9f2a"
        var source = "store"
        var team: String?
        var problem: String?
    }

    private let lock = NSLock()
    private var kept: [Kept]
    private var log: [(key: String, body: String)] = []
    private var answers: [String: (Int, String)] = [:]
    private var failures: [String: URLError.Code] = [:]
    private var before: [String: @Sendable (Vault) -> Void] = [:]
    /// The workspace a test finds, by credential; "T1" for the rest.
    private var found: [String: String] = [:]

    init(_ kept: Kept...) { self.kept = kept }

    var keys: [String] { lock.withLock { log.map(\.key) } }
    func count(_ key: String) -> Int { keys.filter { $0 == key }.count }
    var sentAnything: String { lock.withLock { log.map(\.body).joined() } }
    func answer(_ key: String, _ status: Int, _ body: String) { lock.withLock { answers[key] = (status, body) } }
    func fail(_ key: String, _ code: URLError.Code) { lock.withLock { failures[key] = code } }
    func works(_ key: String) { lock.withLock { answers[key] = nil; failures[key] = nil } }
    /// Runs as the request arrives: what another client does meanwhile.
    func meanwhile(_ key: String, _ change: @escaping @Sendable (Vault) -> Void) { lock.withLock { before[key] = change } }
    func edit(_ id: String, _ change: (inout Kept) -> Void) { lock.withLock { if let i = kept.firstIndex(where: { $0.id == id }) { change(&kept[i]) } } }
    func drop(_ id: String) { lock.withLock { kept.removeAll { $0.id == id } } }
    func finds(_ team: String, for id: String) { lock.withLock { found[id] = team } }

    private static func json(_ k: Kept) -> String {
        let identity = k.team.map { #"{"teamId":"\#($0)","teamName":"Acme","userId":"U1","userName":"me"}"# } ?? "null"
        let problem = k.problem.map { #"{"code":"\#($0)","message":"refused"}"# } ?? "null"
        return #"{"id":"\#(k.id)","kind":"\#(k.kind)","set":true,"last4":\#(k.last4.map { "\"\($0)\"" } ?? "null"),"source":"\#(k.source)","host":"slack.com","identity":\#(identity),"scopes":null,"updatedAt":null,"problem":\#(problem)}"#
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let key = "\(request.httpMethod ?? "") \(request.url!.path())"
        let body = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let hook = lock.withLock { log.append((key, body)); return before[key] }
        hook?(self)
        if let code = lock.withLock({ failures[key] }) { throw URLError(code) }
        let (status, text) = lock.withLock { () -> (Int, String) in
            if let answer = answers[key] { return answer }
            let parts = request.url!.path().split(separator: "/").map(String.init)
            let id = parts.count > 2 ? parts[2] : ""
            switch (request.httpMethod ?? "", parts.last ?? "") {
            case ("GET", _): return (200, #"{"credentials":[\#(kept.map(Self.json).joined(separator: ","))]}"#)
            case ("POST", "credentials"):
                let new = Kept(id: "new", last4: Self.last4(body))
                kept.append(new)
                return (201, Self.json(new))
            case ("POST", "test"):
                guard let i = kept.firstIndex(where: { $0.id == id }) else { return (404, #"{"error":"not_found","message":"no such"}"#) }
                let team = found[id] ?? "T1"
                kept[i].team = team
                return (200, #"{"ok":true,"identity":{"teamId":"\#(team)","teamName":"Acme","userId":"U1","userName":"me"},"scopes":["chat:write"],"expiresAt":null}"#)
            case ("PUT", _):
                guard let i = kept.firstIndex(where: { $0.id == id }) else { return (404, #"{"error":"not_found","message":"no such"}"#) }
                kept[i].last4 = Self.last4(body)
                kept[i].source = "store"
                return (200, Self.json(kept[i]))
            case ("DELETE", _): kept.removeAll { $0.id == id }; return (204, "")
            default: return (404, "{}")
            }
        }
        return (Data(text.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    private static func last4(_ body: String) -> String? {
        struct Body: Decodable { let userToken: String? }
        return (try? JSONDecoder().decode(Body.self, from: Data(body.utf8)))?.userToken.map { String($0.suffix(4)) }
    }

    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, AsyncThrowingStream { $0.finish() })
    }
}

@MainActor
@Suite struct CredentialDeskTests {
    private func desk(_ vault: Vault, at endpoint: MachineEndpoint = .default) -> CredentialDesk {
        CredentialDesk(.slack) { MachineClient(endpoint: endpoint, transport: vault, tokenPath: nil, tokens: { _ in "t" }) }
    }

    // MARK: The list

    @Test func itListsItsOwnKindAndSaysWhyItCouldNot() async {
        let vault = Vault(.init(id: "a", team: "T1"), .init(id: "g", kind: "github"))
        let d = desk(vault)
        await d.load()
        #expect(d.credentials.map(\.id) == ["a"] && d.problem == nil && d.isRead)
        vault.answer("GET /settings/credentials", 401, #"{"error":"token_required","message":"credentials need a machine with an API token"}"#)
        await d.load()
        #expect(d.problem == "credentials need a machine with an API token")
        #expect(d.credentials.map(\.id) == ["a"], "what was read stays")
    }

    @Test func testSaysYesOrTheServicesNoAndReadsTheListAgain() async {
        let vault = Vault(.init(id: "a"))
        let d = desk(vault)
        await d.load()
        await d.test("a")
        #expect(d.answers["a"] == .worked && d.credentials[0].identity?.teamId == "T1")
        vault.answer("POST /settings/credentials/a/test", 200, #"{"ok":false,"error":"unauthorized","message":"Slack refused it"}"#)
        await d.test("a")
        #expect(d.answers["a"] == .failed("Slack refused it"))
        vault.answer("POST /settings/credentials/a/test", 409, #"{"error":"identity_taken","message":"b has it"}"#)
        await d.test("a")
        #expect(d.answers["a"] == .failed("b has it"))
    }

    @Test func addingTestsItAndOneThatFailsIsStillThereToTryAgain() async {
        let vault = Vault()
        let d = desk(vault)
        vault.answer("POST /settings/credentials/new/test", 200, #"{"ok":false,"error":"unauthorized","message":"Slack refused it"}"#)
        #expect(await d.add(.slack(userToken: "xoxp-a-long-enough-token-5678")) == "new")
        #expect(d.credentials.map(\.id) == ["new"] && d.answers["new"] == .failed("Slack refused it"))
    }

    /// The request went out and no answer came: the machine may have it. The list is read, and nothing is sent twice.
    @Test func addingWithNoAnswerReadsTheListInstead() async {
        let vault = Vault(.init(id: "a"))
        let d = desk(vault)
        vault.fail("POST /settings/credentials", .timedOut)
        #expect(await d.add(.slack(userToken: "xoxp-a-long-enough-token-5678")) == nil)
        #expect(d.problem == MachineError.noAnswer.message)
        #expect(vault.keys == ["POST /settings/credentials", "GET /settings/credentials"])
    }

    @Test func removingTakesItOffTheMachineAndARefusalIsSaid() async {
        let vault = Vault(.init(id: "a"))
        let d = desk(vault)
        await d.load()
        vault.answer("DELETE /settings/credentials/a", 404, #"{"error":"not_found","message":"no credential by that id"}"#)
        await d.remove("a")
        #expect(d.problem == "no credential by that id")
        vault.works("DELETE /settings/credentials/a")
        await d.remove("a")
        #expect(d.credentials.isEmpty && d.problem == nil)
    }

    // MARK: The hand-over

    @Test func forgettingDropsAllOfItAndAnAnswerThatLandsAfter() async {
        let vault = Vault()
        let d = desk(vault)
        vault.meanwhile("POST /settings/credentials/new/test") { _ in DispatchQueue.main.sync { MainActor.assumeIsolated { d.forget() } } }
        await d.add(.slack(userToken: "xoxp-a-long-enough-token-1234"))
        #expect(d.credentials.isEmpty && !d.isRead && d.answers.isEmpty && d.work.isEmpty)
    }

    @Test func nothingItHoldsOrPrintsHasTheSecret() async {
        let d = desk(Vault())
        await d.add(.slack(userToken: "xoxp-a-long-enough-token-1234"))
        var dumped = ""
        dump(d, to: &dumped)
        #expect(!dumped.contains("long-enough"))
    }

    @Test func aTypedSecretIsTakenWithoutItsSpacesOrNotAtAll() {
        #expect(MachineCredentialSecret.typed(.slack, ["userToken": "  xoxp-1 \n", "appToken": ""]) == .slack(userToken: "xoxp-1"))
        #expect(MachineCredentialSecret.typed(.slack, ["userToken": "xoxp 1"]) == nil, "a space inside is no token")
        #expect(MachineCredentialSecret.typed(.slack, ["userToken": ""]) == nil)
        #expect(MachineCredentialSecret.typed(.slack, ["userToken": "x", "appToken": "a b"]) == nil)
        #expect(MachineCredentialSecret.typed(.github, ["token": "ghp_1"]) == .github(token: "ghp_1"))
        #expect(MachineCredentialSecret.typed(.jira, ["site": " acme.atlassian.net ", "email": "me@acme.com", "token": "t"])
                == .jira(site: "acme.atlassian.net", email: "me@acme.com", token: "t"))
        #expect(MachineCredentialSecret.typed(.jira, ["site": "acme", "email": "", "token": "t"]) == nil)
    }
}
