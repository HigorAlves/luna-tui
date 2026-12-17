import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A scripted machine: answers by "METHOD path", keeps every request as it came, and has an event
/// stream the test writes into. Nothing here reaches a network.
final class FakeMachine: MachineTransport, @unchecked Sendable {
    /// One request, as the machine would see it.
    struct Call {
        let method: String
        let url: URL
        let headers: [String: String]
        let data: Data?
        var path: String { url.path() }
        var key: String { "\(method) \(path)" }
        var query: [String: String] {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return Dictionary(items.map { ($0.name, $0.value ?? "") }) { _, last in last }
        }
        /// The body, whatever its shape; nil when there was none or it isn't JSON.
        var json: WireValue? { data.flatMap { try? JSONDecoder().decode(WireValue.self, from: $0) } }

        init(_ request: URLRequest) {
            method = request.httpMethod ?? ""
            url = request.url!
            headers = request.allHTTPHeaderFields ?? [:]
            data = request.httpBody
        }
    }

    private let lock = NSLock()
    private var answers: [String: (Int, String)] = [:]
    private var headers: [String: [String: String]] = [:]
    private var handlers: [String: @Sendable (Call) -> (Int, String)] = [:]
    private var failures: [String: URLError.Code] = [:]
    private var log: [Call] = []
    private var opens: [Call] = []
    private var replayed: [(String, String)] = []
    private var stream: AsyncThrowingStream<String, Error>.Continuation?
    private var held: [String: [UUID: CheckedContinuation<Void, Never>]] = [:]
    private var noReady = false
    private var holding: Set<String> = []

    func answer(_ key: String, _ status: Int = 200, _ body: String) { lock.withLock { answers[key] = (status, body); handlers[key] = nil } }

    /// `key` is answered by what the request says.
    func respond(_ key: String, _ handler: @escaping @Sendable (Call) -> (Int, String)) { lock.withLock { handlers[key] = handler } }

    /// What `key`'s answers carry beside their body.
    func header(_ key: String, _ name: String, _ value: String) { lock.withLock { headers[key, default: [:]][name] = value } }

    /// `key` gets no answer at all; nil answers again.
    func fail(_ key: String, _ code: URLError.Code?) { lock.withLock { failures[key] = code } }

    /// Every request but the streams', in order.
    var calls: [Call] { lock.withLock { log } }
    var requests: [String] { calls.map(\.key) }
    func count(_ key: String) -> Int { requests.filter { $0 == key }.count }
    func last(_ key: String) -> Call? { calls.last { $0.key == key } }
    /// A flat body of strings, as most of the machine's are.
    func body(_ key: String) -> [String: String] {
        (last(key)?.data).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    /// Each stream opened, in order.
    var streamCalls: [Call] { lock.withLock { opens } }
    var streams: Int { streamCalls.count }
    /// What the next streams say before `ready`.
    func replay(_ events: [(String, String)]) { lock.withLock { replayed = events } }

    /// The next streams don't say `ready` by themselves: the test sends it.
    var holdReady: Bool {
        get { lock.withLock { noReady } }
        set { lock.withLock { noReady = newValue } }
    }

    /// Keeps `key`'s answers back until `release`, or until who asked is cancelled.
    func hold(_ key: String) { _ = lock.withLock { holding.insert(key) } }
    func release(_ key: String) {
        let waiting = lock.withLock { holding.remove(key); return held.removeValue(forKey: key) ?? [:] }
        waiting.values.forEach { $0.resume() }
    }

    func send(_ event: String, _ data: String = "{}") {
        let stream = lock.withLock { self.stream }
        stream?.yield("event: \(event)"); stream?.yield("data: \(data)"); stream?.yield("")
    }
    func drop() { lock.withLock { stream }?.finish() }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let call = Call(request), key = call.key
        lock.withLock { log.append(call) }
        if lock.withLock({ holding.contains(key) }) {
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { c in
                    let now = lock.withLock { () -> Bool in
                        guard holding.contains(key), !Task.isCancelled else { return true }
                        held[key, default: [:]][id] = c; return false
                    }
                    if now { c.resume() }
                }
            } onCancel: {
                lock.withLock { held[key]?.removeValue(forKey: id) }?.resume()
            }
            // As URLSession: a request cut short fails, whatever the answer would have been.
            if Task.isCancelled { throw URLError(.cancelled) }
        }
        if let code = lock.withLock({ failures[key] }) { throw URLError(code) }
        let handler = lock.withLock { handlers[key] }
        let (status, body) = handler?(call) ?? lock.withLock { answers[key] } ?? (404, #"{"error":"not_found","message":"nothing at \#(key)"}"#)
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: lock.withLock { headers[key] })!)
    }

    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        let (lines, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        let first = lock.withLock { stream = continuation; opens.append(Call(request)); return replayed }
        for (event, data) in holdReady ? first : first + [("ready", "{}")] {
            continuation.yield("event: \(event)"); continuation.yield("data: \(data)"); continuation.yield("")
        }
        return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, lines)
    }
}

/// A flag a test flips and a client reads from anywhere.
final class FakeSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var on: Bool
    init(_ on: Bool) { self.on = on }
    var value: Bool { get { lock.withLock { on } } set { lock.withLock { on = newValue } } }
}

/// What the connection hands Luna, kept by the test instead of the app's state.
@MainActor
final class FakeHost {
    /// Whether a machine is set up (a token) for the connection under test; read off the main actor by its client.
    private let setUp = FakeSwitch(true)
    var on: Bool { get { setUp.value } set { setUp.value = newValue } }
    var inboxes: [(snapshot: GitHubSnapshot, readAt: Date?, error: String?)] = []
    var errors: [String] = []
    var alls: [GitHubSnapshot?] = []
    var logged: [String] = []
    var now = Date(timeIntervalSince1970: 1_000_000)
    var forgot = 0
    var endpoint = MachineEndpoint.default

    /// The token the machine is set up with while `on`; none off, as a Mac with no machine set up.
    var tokens: @Sendable (MachineEndpoint) -> String? { { [setUp] _ in setUp.value ? "t" : nil } }
    /// The same, a token of its own for each address, as the machine's per-address tokens are.
    var labelledTokens: @Sendable (MachineEndpoint) -> String? { { [setUp] e in setUp.value ? "for \(e.label)" : nil } }
    var token: @Sendable () -> String? { { [setUp] in setUp.value ? "t" : nil } }

    var host: MachineHost {
        MachineHost(problem: { _ in },
                    inbox: { self.inboxes.append(($0, $1, $2)) }, error: { self.errors.append($0) },
                    activity: { _ in }, all: { self.alls.append($0) }, forget: { self.forgot += 1 },
                    log: { self.logged.append($0) }, now: { self.now })
    }
}

@MainActor
func eventually(_ what: String = "", _ check: @MainActor () -> Bool) async {
    // Twenty seconds, for a runner under load; it costs only what never happens.
    let end = ContinuousClock.now + .seconds(20)
    while ContinuousClock.now < end {
        if check() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("never happened: \(what)")
}
