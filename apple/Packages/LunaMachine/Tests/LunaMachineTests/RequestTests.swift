import Foundation
import Testing
@testable import LunaMachine

/// Answers one thing, and keeps the requests as they went out.
final class Wire: MachineTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [URLRequest] = []
    private var queue: [(Int, String, [String: String])]
    var requests: [URLRequest] { lock.withLock { log } }
    var last: URLRequest? { requests.last }
    var lastBody: WireValue? { last?.httpBody.flatMap { try? JSONDecoder().decode(WireValue.self, from: $0) } }

    init(_ status: Int = 200, _ body: String = "{}", headers: [String: String] = [:]) { queue = [(status, body, headers)] }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (status, body, headers) = lock.withLock { log.append(request); return queue[0] }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }

    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, AsyncThrowingStream { $0.finish() })
    }

    var client: MachineClient { MachineClient(transport: self, tokenPath: "/tmp/token", token: { "t" }) }
}

@Suite struct MachinePathTests {
    @Test func aPartOfAPathIsOnePartWhateverItHolds() {
        #expect(MachinePath("budgets", "repo", "github.com/acme/app").encoded == "/budgets/repo/github.com%2Facme%2Fapp")
        #expect(MachinePath("tasks", "a b?c#d%").encoded == "/tasks/a%20b%3Fc%23d%25")
        #expect(MachinePath("slack", "items", "T1:C2:1700.5").encoded == "/slack/items/T1:C2:1700.5")
    }

    /// "." and ".." are read as steps, encoded or not: none is sent.
    @Test func aPartThatIsAStepOrNothingLeadsNowhere() {
        for part in ["..", ".", ""] { #expect(MachinePath("tasks", part).isUsable == false, "\(part)") }
        #expect(MachinePath("tasks", "..a").isUsable)
    }

    @Test func itGoesOutAsItIs() async throws {
        let wire = Wire()
        try await wire.client.perform("DELETE", MachinePath("budgets", "repo", "github.com/acme/app"))
        #expect(wire.last?.url?.absoluteString == "http://127.0.0.1:4318/budgets/repo/github.com%2Facme%2Fapp")
        await #expect(throws: MachineError.self) { try await wire.client.perform("DELETE", MachinePath("tasks", "..")) }
        #expect(wire.requests.count == 1)
    }

    @Test func anAddressWithAPathKeepsIt() async throws {
        let wire = Wire()
        let at = wire.client.at(.success(try MachineEndpoint("https://host.example/machine")))
        await #expect(throws: MachineError.noRemoteToken(at: "host.example")) { try await at.perform("GET", MachinePath("jobs")) }
        let remote = MachineClient(endpoint: try MachineEndpoint("https://host.example/machine"), transport: wire, tokens: { _ in "t" })
        try await remote.perform("GET", MachinePath("jobs", "a/b"))
        #expect(wire.last?.url?.absoluteString == "https://host.example/machine/jobs/a%2Fb")
    }
}

@Suite struct RequestConditionTests {
    @Test func ifMatchIsABareNumberAndTheKeyIsSentAsItIs() async throws {
        let wire = Wire()
        let body: [String: WireValue] = ["title": "x"]
        try await wire.client.perform("PATCH", MachinePath("tasks", "t1"), body: body, .ifMatch(4182))
        #expect(wire.last?.value(forHTTPHeaderField: "If-Match") == "4182")
        #expect(wire.last?.value(forHTTPHeaderField: "Idempotency-Key") == nil)
        #expect(wire.lastBody == .object(["title": "x"]))
        try await wire.client.perform("POST", MachinePath("jobs"), body: body, .key("k-1"))
        #expect(wire.last?.value(forHTTPHeaderField: "Idempotency-Key") == "k-1")
        #expect(wire.last?.value(forHTTPHeaderField: "If-Match") == nil)
        try await wire.client.perform("GET", MachinePath("jobs"))
        #expect(wire.last?.value(forHTTPHeaderField: "If-Match") == nil && wire.last?.value(forHTTPHeaderField: "Idempotency-Key") == nil)
    }

    /// 1 to 200 characters, and none that would end the header: not sent without the key it needs.
    @Test(arguments: ["", String(repeating: "k", count: 201), "a\r\nX-Other: b"])
    func aKeyTheMachineWouldNotTakeSendsNothing(_ key: String) async throws {
        let wire = Wire()
        await #expect(throws: MachineError.self) { try await wire.client.perform("POST", MachinePath("jobs"), body: ["a": "b"], .key(key)) }
        #expect(wire.requests.isEmpty)
    }

    @Test func anAnswerOfAnyTwoHundredIsTakenWhenNoneIsNamed() async throws {
        try await Wire(204, "").client.perform("DELETE", MachinePath("jobs", "j1"))
        await #expect(throws: MachineError.self) { try await Wire(302, "").client.perform("DELETE", MachinePath("jobs", "j1")) }
    }

    @Test func theTaskListSaysTheSeqOfItsSnapshotWhenTheMachineDoes() async throws {
        #expect(try await Wire(200, "[]", headers: ["X-Luna-Seq": "77"]).client.tasks().newest == 77)
        #expect(try await Wire(200, "[]").client.tasks().newest == 0)
        #expect(try await Wire(200, "[]", headers: ["X-Luna-Seq": "soon"]).client.tasks().newest == 0)
    }
}

@Suite struct MachineRefusalTests {
    private func refusal(_ status: Int, _ body: String) async -> MachineError? {
        do { try await Wire(status, body).client.perform("POST", MachinePath("x")); return nil }
        catch { return error as? MachineError }
    }

    @Test(arguments: zip(
        ["stale_gate", "invalid_transition", "illegal_move", "local_session", "session_held", "session_mismatch", "idempotency_conflict", "idempotency_pending",
         "id_taken", "site_required", "workspace_required", "no_account", "identity_taken", "no_secret", "limit_too_low"],
        [MachineRefusal.staleGate, .invalidTransition, .illegalMove, .localSession, .sessionHeld, .sessionMismatch, .idempotencyConflict, .idempotencyPending,
         .idTaken, .siteRequired, .workspaceRequired, .noAccount, .identityTaken, .noSecret, .limitTooLow]))
    func everyConflictOfTheContractHasAName(_ code: String, _ expected: MachineRefusal) async {
        let error = await refusal(409, #"{"error":"\#(code)","message":"why"}"#)
        #expect(error?.refusal == expected && error?.message == "why" && error?.code == code)
    }

    @Test func theOthersOfTheContractToo() async {
        #expect(await refusal(400, #"{"error":"unknown_ref","message":"b"}"#)?.refusal == .unknownRef)
        #expect(await refusal(400, #"{"error":"unsupported_host","message":"b"}"#)?.refusal == .unsupportedHost)
        #expect(await refusal(400, #"{"error":"reason_required","message":"b"}"#)?.refusal == .reasonRequired)
        #expect(await refusal(428, #"{"error":"precondition_required","message":"b"}"#)?.refusal == .preconditionRequired)
        #expect(await refusal(409, #"{"error":"new_one","message":"b"}"#)?.refusal == .other("new_one"))
    }

    @Test func aStaleSeqCarriesTheItemAsItIsNow() async throws {
        let error = try #require(await refusal(409, #"{"error":"stale_seq","message":"title changed","current":{"id":"t1","title":"theirs","seq":4190}}"#))
        struct Titled: Decodable, Equatable { let title: String; let seq: Int }
        #expect(error.refusal == .staleSeq(current: .object(["id": "t1", "title": "theirs", "seq": 4190])))
        #expect(error.current(as: Titled.self) == Titled(title: "theirs", seq: 4190))
        #expect(await refusal(409, #"{"error":"stale_seq","message":"m"}"#)?.refusal == .staleSeq(current: nil))
        #expect(await refusal(409, #"{"error":"stale_rev","message":"m","current":{"rev":3}}"#)?.refusal == .staleRev(current: .object(["rev": 3])))
        #expect(await refusal(409, #"{"error":"not_ready","message":"m"}"#)?.current == nil)
    }

    /// A 401 is the token's, but for the one that says the machine itself has none.
    @Test func aMachineWithNoTokenIsNotARefusedOne() async {
        #expect(await refusal(401, #"{"error":"unauthorized","message":"no"}"#) == .unauthorized)
        #expect(await refusal(401, "") == .unauthorized)
        #expect(await refusal(401, #"{"error":"token_required","message":"the machine has no token"}"#)?.refusal == .tokenRequired)
    }

    @Test func whatIsNoRefusalHasNone() {
        #expect(MachineError.noAnswer.refusal == nil && MachineError.unauthorized.refusal == nil)
    }
}

/// Bytes and streams of their own (an artifact, a run's log), for the domains that read them.
@Suite struct RawRequestTests {
    private final class Lines: MachineTransport, @unchecked Sendable {
        var asked: URLRequest?
        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw URLError(.unsupportedURL) }
        func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
            asked = request
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    AsyncThrowingStream { c in
                        for line in ["event: line", "id: 7", #"data: {"n":7}"#, "", "event: end", "data: {}", ""] { c.yield(line) }
                        c.finish()
                    })
        }
    }

    @Test func bytesComeAsTheyAreWithWhatTheAnswerSaysOfThem() async throws {
        let wire = Wire(206, "abc", headers: ["Content-Range": "bytes 0-2/9"])
        let (data, response) = try await wire.client.bytes(MachinePath("tasks", "t", "artifacts", "a"), headers: ["Range": "bytes=0-2"])
        #expect(data == Data("abc".utf8) && response.statusCode == 206)
        #expect(wire.last?.value(forHTTPHeaderField: "Range") == "bytes=0-2")
        #expect(wire.last?.value(forHTTPHeaderField: "Accept") == "*/*")
        await #expect(throws: MachineError.self) { try await Wire(404, "").client.bytes(MachinePath("x")) }
    }

    @Test func aStreamOfItsOwnIsItsEvents() async throws {
        let lines = Lines()
        let client = MachineClient(transport: lines, tokenPath: "/tmp/t", token: { "t" })
        var heard: [ServerSentEvent] = []
        for try await event in try await client.serverEvents(MachinePath("tasks", "t", "runs", "r", "log", "stream"), headers: ["Last-Event-ID": "6"]) { heard.append(event) }
        #expect(heard.map(\.event) == ["line", "end"] && heard.first?.id == "7")
        #expect(lines.asked?.value(forHTTPHeaderField: "Last-Event-ID") == "6")
        #expect(lines.asked?.value(forHTTPHeaderField: "Accept") == "text/event-stream")
    }
}
