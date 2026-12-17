import Foundation
import Testing
import LunaCore
@testable import LunaNetworking

/// Sleeps recorded, never taken.
final class Sleeps: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Duration] = []
    var values: [Duration] { lock.withLock { all } }
    var sleep: @Sendable (Duration) async -> Void { { [self] d in lock.withLock { all.append(d) } } }
}

@Suite struct TransportTests {
    @Test func transportIsEphemeral() {
        #expect(URLSessionTransport().isEphemeral)
        #expect(URLSessionTransport(.init(requestTimeout: 5, followsRedirects: false)).isEphemeral)
    }
}

@Suite struct EndpointTests {
    @Test func buildsJSONAndQuery() throws {
        let e = Endpoint.post("https://x.test/a", body: .json(["k": "v"]), headers: ["X-Y": "1"])
        let r = try e.urlRequest()
        #expect(r.httpMethod == "POST")
        #expect(r.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(r.value(forHTTPHeaderField: "X-Y") == "1")
        let g = try Endpoint.get("https://x.test/a?b=1", query: [URLQueryItem(name: "c", value: "2")]).urlRequest()
        #expect(g.url?.absoluteString == "https://x.test/a?b=1&c=2")
    }

    @Test func formEncodingMatchesURLSearchParams() {
        #expect(Form.encode([("a b", "c&d"), ("e", "*-._~")]) == "a+b=c%26d&e=*-._%7E")
    }
}

@Suite struct ClientTests {
    @Test func serverErrorsRetriedAfterOneThenThreeSeconds() async throws {
        let sleeps = Sleeps()
        let fake = FakeTransport([.text("", status: 500), .text("", status: 502), .text("ok")])
        let client = HTTPClient(transport: fake, retry: .backoffThenRetryAfterOnce, sleep: sleeps.sleep)
        let reply = try await client.send(.get("https://x.test/"))
        #expect(reply.isSuccess)
        #expect(sleeps.values == [.seconds(1), .seconds(3)])
        #expect(fake.requests.count == 3)
    }

    @Test func serverErrorGivenBackAfterTheBackoffRunsOut() async throws {
        let fake = FakeTransport([.text("", status: 500), .text("", status: 500), .text("", status: 500), .text("", status: 500)])
        let reply = try await HTTPClient(transport: fake, retry: .backoffThenRetryAfterOnce, sleep: Sleeps().sleep).send(.get("https://x.test/"))
        #expect(reply.status == 500)
        #expect(fake.requests.count == 3)
    }

    @Test func rateLimitWaitsItsRetryAfterOnce() async throws {
        let sleeps = Sleeps()
        let limited = FakeTransport.Answer.text("", status: 429, headers: ["Retry-After": "2"])
        let fake = FakeTransport([limited, limited])
        let reply = try await HTTPClient(transport: fake, retry: .backoffThenRetryAfterOnce, sleep: sleeps.sleep).send(.get("https://x.test/"))
        #expect(reply.status == 429)
        #expect(reply.throttleWait == 2)
        #expect(sleeps.values == [.milliseconds(2000)])
    }

    @Test func waitOnceUpToACap() async throws {
        let sleeps = Sleeps()
        let long = FakeTransport([.text("", status: 429, headers: ["Retry-After": "6"])])
        let r1 = try await HTTPClient(transport: long, retry: .waitOnce(upTo: 5), sleep: sleeps.sleep).send(.get("https://x.test/"))
        #expect(r1.status == 429 && sleeps.values.isEmpty)
        let short = FakeTransport([.text("", status: 429, headers: ["Retry-After": "5"]), .text("ok")])
        let r2 = try await HTTPClient(transport: short, retry: .waitOnce(upTo: 5), sleep: sleeps.sleep).send(.get("https://x.test/"))
        #expect(r2.isSuccess && sleeps.values.count == 1)
    }

    @Test func retryAfterFallsBackToExponentialAndStopsAtTwoWaits() async throws {
        let sleeps = Sleeps()
        let fake = FakeTransport([.text("", status: 503), .text("", status: 429), .text("", status: 503)])
        let reply = try await HTTPClient(transport: fake, retry: .retryAfter(cap: 120), sleep: sleeps.sleep).send(.get("https://x.test/"))
        #expect(reply.status == 503)
        #expect(sleeps.values == [.milliseconds(2000), .milliseconds(4000)])
        #expect(reply.throttleWait == 8)
    }

    @Test func a401IsRenewedOnce() async throws {
        let fake = FakeTransport([.text("", status: 401), .text("ok")])
        let auth = AuthProvider.bearer(token: { "old" }, renew: { "new" })
        let reply = try await HTTPClient(transport: fake, auth: auth).send(.get("https://x.test/"))
        #expect(reply.isSuccess)
        #expect(fake.requests.map { $0.value(forHTTPHeaderField: "Authorization") } == ["Bearer old", "Bearer new"])
    }

    @Test func aSecond401IsRefused() async throws {
        let fake = FakeTransport([.text("", status: 401), .text("", status: 401), .text("ok")])
        let auth = AuthProvider.bearer(token: { "old" }, renew: { "new" })
        let reply = try await HTTPClient(transport: fake, auth: auth).send(.get("https://x.test/"))
        #expect(reply.signInRefused && reply.status == 401)
        #expect(fake.requests.count == 2)
    }

    @Test func logSeesMethodPathAndStatusOnly() async throws {
        final class Box: @unchecked Sendable { var entries: [HTTPLog.Entry] = [] }
        let box = Box()
        let fake = FakeTransport([.text("secret body")])
        _ = try await HTTPClient(transport: fake, log: HTTPLog { box.entries.append($0) })
            .send(.post("https://x.test/p/q?token=1", body: .data(Data("secret".utf8), contentType: "text/plain")))
        #expect(box.entries == [HTTPLog.Entry(method: "POST", path: "/p/q", status: 200)])
    }

    @Test func transportErrorsPropagateAndAreLoggedAsStatusZero() async {
        final class Box: @unchecked Sendable { var entries: [HTTPLog.Entry] = [] }
        let box = Box()
        let fake = FakeTransport([.drop(.notConnectedToInternet)])
        await #expect(throws: URLError.self) { _ = try await HTTPClient(transport: fake, log: HTTPLog { box.entries.append($0) }).send(.get("https://x.test/")) }
        #expect(box.entries.map(\.status) == [0])
    }
}

@Suite struct PagingTests {
    @Test func followsNextLinksUpToTheLimit() async throws {
        let items = try await Paging.collect(from: 1, pages: 10, limit: 3) { n in ([n], n + 1) }
        #expect(items == [1, 2, 3])
        let end = try await Paging.collect(from: 1, pages: 10) { n in ([n], n < 2 ? n + 1 : nil) }
        #expect(end == [1, 2])
        let one = try await Paging.collect(from: 1, pages: 0) { n in ([n], n + 1) }
        #expect(one == [1])
    }

    @Test func startAt() {
        #expect(Paging.nextStart(startAt: 0, count: 50, total: 120) == 50)
        #expect(Paging.nextStart(startAt: 100, count: 20, total: 120) == nil)
        #expect(Paging.nextStart(startAt: 0, count: 0, total: nil) == nil)
    }
}

@Suite struct SSETests {
    @Test func parsesEvents() async throws {
        let body = ": hi\nevent: a\ndata: 1\ndata: 2\nid: 7\n\ndata: x\n\n"
        let fake = FakeTransport([.text(body)])
        var got: [SSEEvent] = []
        for try await e in try await ServerSentEvents.events(for: .get("https://x.test/e"), transport: fake) { got.append(e) }
        #expect(got == [SSEEvent(event: "a", data: "1\n2", id: "7"), SSEEvent(event: nil, data: "x", id: nil)])
        #expect(fake.requests[0].value(forHTTPHeaderField: "Accept") == "text/event-stream")
    }

    @Test func nonSuccessThrows() async {
        let fake = FakeTransport([.text("", status: 403)])
        await #expect(throws: HTTPStatusError.self) { _ = try await ServerSentEvents.events(for: .get("https://x.test/e"), transport: fake) }
    }
}
