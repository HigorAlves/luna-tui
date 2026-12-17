import Foundation
import Testing
@testable import LunaMachine

@Suite struct MachineEndpointTests {
    private func problem(_ text: String) -> MachineEndpoint.Problem? {
        do { _ = try MachineEndpoint(text); return nil } catch { return error }
    }

    @Test func theDefaultIsThisMacOverHTTP() throws {
        #expect(MachineEndpoint.default.url.absoluteString == "http://127.0.0.1:4318")
        #expect(MachineEndpoint.default.label == "127.0.0.1:4318" && MachineEndpoint.default.isLoopback)
        #expect(try MachineEndpoint("http://127.0.0.1:4318") == .default)
    }

    @Test(arguments: ["http://localhost:4318", "http://LOCALHOST", "http://127.3.2.1:9", "http://[::1]:4318", "https://127.0.0.1"])
    func loopbackMayBeHTTP(_ text: String) throws {
        #expect(try MachineEndpoint(text).isLoopback)
    }

    @Test(arguments: ["http://machine.example.com", "http://192.168.1.4:4318", "http://127.0.0.1.example.com", "http://localhost.example.com",
                      "http://127.0.0.256", "http://0127.0.0.1", "http://0.0.0.0:4318", "http://[::]:4318", "http://127.1"])
    func anyOtherHostMustBeHTTPS(_ text: String) throws {
        guard case .needsHTTPS(let host)? = problem(text) else { Issue.record("not refused for http: \(text)"); return }
        #expect(problem(text)?.message.contains(host) == true && problem(text)?.message.contains("https") == true)
        let secure = try MachineEndpoint(text.replacingOccurrences(of: "http://", with: "https://"))
        #expect(!secure.isLoopback)
    }

    @Test func anAddressWithoutASchemeIsHTTPOnThisMacAndHTTPSElsewhere() throws {
        #expect(try MachineEndpoint("  127.0.0.1:4400 ").url.absoluteString == "http://127.0.0.1:4400")
        #expect(try MachineEndpoint("machine.example.com").url.absoluteString == "https://machine.example.com")
    }

    @Test func aPathStaysWithoutItsLastSlashAndTheLabelNamesTheHost() throws {
        let e = try MachineEndpoint("https://example.com:8443/luna/")
        #expect(e.url.absoluteString == "https://example.com:8443/luna" && e.label == "example.com:8443")
    }

    /// One machine, one spelling: what is kept for it is kept by its address.
    @Test func theDefaultPortIsNoPort() throws {
        #expect(try MachineEndpoint("https://Example.com:443/Luna//").url.absoluteString == "https://example.com/Luna")
        #expect(try MachineEndpoint("http://localhost:80") == MachineEndpoint("http://localhost"))
        #expect(try MachineEndpoint("https://example.com:80").label == "example.com:80")
    }

    @Test func whatIsNoAddressIsSaid() {
        #expect(problem("   ") == .empty)
        #expect(problem("ftp://example.com") == .notAnAddress)
        #expect(problem("https://") == .notAnAddress)
        #expect(problem("https://exa mple.com") == .notAnAddress)
        #expect(problem("https://example.com/?x=1") == .notAnAddress)
        #expect(problem("https://example.com/#x") == .notAnAddress)
        // A secret never sits in an address, which is kept in plain preferences.
        #expect(problem("https://me:secret@example.com") == .hasCredentials)
        #expect(problem("https://me:secret@example.com")?.message.contains("secret") == false)
        for p in [MachineEndpoint.Problem.empty, .notAnAddress, .hasCredentials] { #expect(!p.message.isEmpty) }
    }
}

@Suite struct EndpointTokenTests {
    private let remote = try! MachineEndpoint("https://machine.example.com")

    @Test func thisMacsTokenNeverGoesToAnotherHost() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: MachineToken.path(home: home).deletingLastPathComponent(), withIntermediateDirectories: true)
        try "from-file".write(to: MachineToken.path(home: home), atomically: true, encoding: .utf8)
        let env = ["MACHINE_API_TOKEN": "from-env"]
        #expect(MachineToken.read(for: remote, environment: env, home: home) == nil)
        #expect(MachineToken.read(for: remote, environment: env, home: home) { "kept for \($0.label)" } == "kept for machine.example.com")
        #expect(MachineToken.read(for: remote, environment: env, home: home) { _ in "  " } == nil)
        // On this Mac nothing changes, and the provider isn't asked.
        #expect(MachineToken.read(for: .default, environment: env, home: home) { _ in "provider" } == "from-env")
        #expect(MachineToken.read(for: .default, environment: [:], home: home) { _ in "provider" } == "from-file")
    }

    @Test func eachRequestAsksForItsEndpointsTokenAndGoesThere() async throws {
        let t = Recording()
        let client = MachineClient(endpoint: remote, transport: t, tokens: { "for \($0.label)" })
        _ = try? await client.health()
        #expect(t.requests.last?.url?.absoluteString == "https://machine.example.com/health")
        #expect(t.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer for machine.example.com")
        _ = try? await client.at(.success(.default)).health()
        #expect(t.requests.last?.url?.absoluteString == "http://127.0.0.1:4318/health")
        #expect(t.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer for 127.0.0.1:4318")
    }

    /// Whether something answers there, asked without the token: any HTTP answer is one.
    @Test func whetherItAnswersIsAskedWithoutTheToken() async {
        let t = Recording()
        #expect(await MachineClient(transport: t, tokens: { _ in nil }).answers(within: .seconds(1)) == .answers)
        #expect(t.requests.last?.value(forHTTPHeaderField: "Authorization") == nil && t.requests.last?.url?.path() == "/health")
        #expect(await MachineClient(transport: Recording(fails: true), tokens: { _ in "t" }).answers(within: .seconds(1)) == .silent)
        #expect(await MachineClient(transport: Recording(code: .networkConnectionLost), tokens: { _ in "t" }).answers(within: .seconds(1)) == .unknown)
        #expect(await MachineClient(transport: t, tokens: { _ in "t" }).at(.failure(.empty)).answers(within: .seconds(1)) == .unknown)
    }

    @Test func aTokenThatChangedIsSeenWithoutBeingShown() {
        let a = MachineClient(transport: Recording(), tokens: { _ in "one" }), b = MachineClient(transport: Recording(), tokens: { _ in "two" })
        #expect(a.tokenFingerprint == MachineClient(transport: Recording(), tokens: { _ in "one" }).tokenFingerprint)
        #expect(a.tokenFingerprint != b.tokenFingerprint)
        #expect(MachineClient(transport: Recording(), tokens: { _ in nil }).tokenFingerprint == nil)
    }

    @Test func anEndpointRefusedSendsNothingAndSaysWhy() async throws {
        let t = Recording()
        let client = MachineClient(transport: t, tokens: { _ in "t" }).at(.failure(.needsHTTPS(host: "example.com")))
        await #expect(throws: MachineError.badEndpoint(.needsHTTPS(host: "example.com"))) { try await client.health() }
        await #expect(throws: MachineError.badEndpoint(.needsHTTPS(host: "example.com"))) { _ = try await client.events() }
        #expect(t.requests.isEmpty)
        #expect(MachineError.badEndpoint(.needsHTTPS(host: "example.com")).message.contains("https"))
    }

    @Test func theWordsNameTheEndpointThatDidntAnswer() async throws {
        let down = MachineClient(endpoint: remote, transport: Recording(fails: true), tokens: { _ in "t" })
        do { _ = try await down.health(); Issue.record("no error") } catch let e as MachineError {
            #expect(e.message == "The Harness isn't running at machine.example.com.")
        }
        do { _ = try await down.at(.success(.default)).health(); Issue.record("no error") } catch let e as MachineError {
            #expect(e.message == "The Harness isn't running at 127.0.0.1:4318.")
        }
        let none = MachineClient(endpoint: remote, transport: Recording(), tokens: { _ in nil })
        await #expect(throws: MachineError.noRemoteToken(at: "machine.example.com")) { try await none.health() }
    }

    /// The one-token client is for this Mac: moved elsewhere it has none to send.
    @Test func theOneTokenClientSendsNothingBeyondThisMac() async throws {
        let t = Recording()
        let client = MachineClient(transport: t, tokenPath: "/tmp/t", token: { "this Mac's" })
        await #expect(throws: MachineError.noRemoteToken(at: "machine.example.com")) { try await client.at(.success(remote)).health() }
        #expect(t.requests.isEmpty)
    }
}

private final class Recording: MachineTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let code: URLError.Code?
    private var log: [URLRequest] = []
    var requests: [URLRequest] { lock.withLock { log } }

    init(fails: Bool = false, code: URLError.Code? = nil) { self.code = code ?? (fails ? .cannotConnectToHost : nil) }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { log.append(request) }
        if let code { throw URLError(code) }
        return (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }

    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        lock.withLock { log.append(request) }
        throw URLError(.cannotConnectToHost)
    }
}
