import Foundation
import LunaRuntime

/// A session on OpenCode 2 (Labs: Session tools, direct build): one
/// `opencode serve` per session, on 127.0.0.1 and a port of its own, with a
/// password of its own (Basic `opencode:<password>`), never in the test host.
/// Its `/api/event` stream is read while it runs (`OpenCodeStream`); a
/// session is made (`POST /api/session`) or found (`GET /api/session/<id>`),
/// a prompt is `POST /api/session/<id>/prompt`, Stop `…/interrupt`. Its
/// permissions join `HookServer`'s one queue and the click goes back as
/// `…/permission/<id>/reply` once or reject, never OpenCode's "always". On
/// OpenCode's own sign-in and providers: Luna hands it no key.
final class OpenCodeTransport: AgentTransport, @unchecked Sendable {
    let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation
    private let lock = NSLock()
    private let cwd: URL
    private var sessionId: String?
    private var server: LineProcess?
    private var base: URL?
    private var password = ""
    private var stream = OpenCodeStream()
    private var reader: Task<Void, Never>?
    private var holds: [String: UUID] = [:]
    private var closed = false
    private let hold: Hold
    private let release: ClaudeCodeTransport.Release
    /// The HTTP side; a test hands in its own.
    private let send: Sender

    typealias Sender = @Sendable (_ request: URLRequest) async throws -> (Data, Int)
    /// Puts a request in front of the user: `HookServer`'s one queue.
    typealias Hold = @Sendable (OpenCodeAsk, HookServer.StreamReply) async -> UUID?

    static func hookServer(_ server: HookServer = .shared) -> Hold { { ask, reply in
        await MainActor.run { server.processPermissionRequest(reply: .stream(reply), payload: ask.payload) }
    } }

    static let urlSession: Sender = { request in
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        let (data, response) = try await URLSession(configuration: config).data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    init(cwd: URL, resume: String? = nil, send: @escaping Sender = OpenCodeTransport.urlSession,
         hold: @escaping Hold = OpenCodeTransport.hookServer(),
         release: @escaping ClaudeCodeTransport.Release = ClaudeCodeTransport.hookServerRelease()) {
        (events, continuation) = AsyncStream.makeStream(of: AgentEvent.self)
        self.cwd = cwd; self.sessionId = resume; self.send = send; self.hold = hold; self.release = release
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Where its server answers, for a test: no process started.
    func attach(base: URL, password: String) {
        lock.withLock { self.base = base; self.password = password }
    }

    func start() async throws {
        if lock.withLock({ base }) == nil {
            #if APPSTORE
            throw Failure(message: "OpenCode needs Luna's direct build.")
            #else
            guard !HookServer.isTestHost else { throw Failure(message: "Not in the test host.") }
            try await launch()
            #endif
        }
        let id = try await openSession()
        lock.withLock { sessionId = id; stream.sessionId = id }
        continuation.yield(.started(sessionId: id))
        listen()
    }

    #if !APPSTORE
    private func launch() async throws {
        let found = await LoginShell.locate("opencode", fallbacks: AgentKind.opencode.fallbacks)
        guard let url = found.url else { throw Failure(message: "OpenCode isn't installed.") }
        let secret = UUID().uuidString.replacingOccurrences(of: "-", with: "") + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        var env = HarnessCredentials.overrides(kind: .opencode, billing: .subscription, key: nil)
        env["OPENCODE_PASSWORD"] = secret
        env["OPENCODE_SERVER_PASSWORD"] = ""
        if let path = found.path { env["PATH"] = path }
        let process = LineProcess(executable: url, arguments: ["serve", "--hostname=127.0.0.1", "--port=0"], cwd: cwd, environment: env)
        try process.run()
        lock.withLock { server = process; password = secret }
        // Its listen line says where it answers; twenty seconds at most.
        let ready = Task { () -> URL? in
            for await line in process.lines { if let u = OpenCodeStream.listenURL(line) { return u } }
            return nil
        }
        let timeout = Task { try? await Task.sleep(for: .seconds(20)); ready.cancel() }
        defer { timeout.cancel() }
        guard let u = await ready.value else {
            process.stop()
            throw Failure(message: "OpenCode's server didn't start: \(process.errorText.suffix(200))")
        }
        lock.withLock { base = u }
    }
    #endif

    private func request(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> [String: Any] {
        guard let base = lock.withLock({ base }) else { throw Failure(message: "OpenCode isn't running.") }
        var r = URLRequest(url: base.appendingPathComponent(path))
        r.httpMethod = method
        let auth = Data("opencode:\(lock.withLock { password })".utf8).base64EncodedString()
        r.setValue("Basic \(auth)", forHTTPHeaderField: "Authorization")
        r.setValue(cwd.path, forHTTPHeaderField: "x-opencode-directory")
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, status) = try await send(r)
        guard (200..<300).contains(status) else {
            let why = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]).flatMap { ($0["error"] as? [String: Any])?["message"] as? String }
            throw Failure(message: why ?? "OpenCode refused it (HTTP \(status)).")
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func openSession() async throws -> String {
        if let id = lock.withLock({ sessionId }) {
            let found = try await request("GET", "/api/session/\(id)")
            if (found["data"] as? [String: Any])?["id"] as? String == id { return id }
        }
        let made = try await request("POST", "/api/session", body: OpenCodeStream.createSession(directory: cwd))
        guard let id = (made["data"] as? [String: Any])?["id"] as? String else { throw Failure(message: "OpenCode made no session.") }
        return id
    }

    /// `/api/event`, read while the session lives.
    private func listen() {
        // The test host connects to nothing: its tests hand lines to `take`.
        guard !HookServer.isTestHost, let base = lock.withLock({ base }) else { return }
        var r = URLRequest(url: base.appendingPathComponent("/api/event"))
        r.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        r.setValue("Basic " + Data("opencode:\(lock.withLock { password })".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        r.timeoutInterval = 3600
        let task = Task { [weak self] in
            guard let (bytes, _) = try? await URLSession(configuration: .ephemeral).bytes(for: r) else { return }
            do {
                for try await line in bytes.lines { self?.take(line) }
            } catch {}
        }
        lock.withLock { reader = task }
    }

    /// One SSE line: what it says to the session, or a permission to hold.
    func take(_ line: String) {
        guard let (kind, data) = OpenCodeStream.event(line) else { return }
        if kind == "permission.asked", let asked = OpenCodeStream.permission(data, cwd: cwd.path),
           data["sessionID"] as? String == lock.withLock({ sessionId }) {
            ask(OpenCodeAsk(id: asked.id, payload: asked.payload))
            return
        }
        if kind == "permission.replied", let id = data["requestID"] as? String ?? data["id"] as? String,
           let token = lock.withLock({ holds.removeValue(forKey: id) }) {
            release(token)   // answered in OpenCode's own TUI
            return
        }
        let said = lock.withLock { stream.receive(kind: kind, data: data) }
        said.forEach { continuation.yield($0) }
    }

    private func ask(_ asked: OpenCodeAsk) {
        let id = asked.id
        let reply = HookServer.StreamReply { [weak self] body in
            guard let self, let session = self.lock.withLock({ self.sessionId }) else { return }
            _ = self.lock.withLock { self.holds.removeValue(forKey: id) }
            Task { _ = try? await self.request("POST", "/api/session/\(session)/permission/\(id)/reply", body: OpenCodeStream.reply(body)) }
        }
        Task { [weak self, hold, release] in
            guard let token = await hold(asked, reply) else { return }
            let kept = self?.lock.withLock { () -> Bool in
                guard !(self?.closed ?? true) else { return false }
                self?.holds[id] = token
                return true
            } ?? false
            if !kept { release(token) }
        }
    }

    func send(_ text: String) async throws {
        guard let id = lock.withLock({ sessionId }) else { throw Failure(message: "OpenCode has no session yet.") }
        _ = try await request("POST", "/api/session/\(id)/prompt", body: OpenCodeStream.prompt(text))
    }

    func setModel(_ model: String?) async throws {}
    func setMode(_ mode: String) async throws {}
    func setEffort(_ effort: String?) async throws {}

    func interrupt() async {
        guard let id = lock.withLock({ sessionId }) else { return }
        _ = try? await request("POST", "/api/session/\(id)/interrupt")
    }

    func stop() {
        let (server, reader, held) = lock.withLock { () -> (LineProcess?, Task<Void, Never>?, [UUID]) in
            closed = true
            defer { self.server = nil; self.reader = nil; holds = [:] }
            return (self.server, self.reader, Array(holds.values))
        }
        reader?.cancel()
        held.forEach(release)
        server?.stop()
        continuation.finish()
    }
}

/// A permission OpenCode asked, as the queue reads it (`OpenCodeStream.permission`).
struct OpenCodeAsk: @unchecked Sendable {
    let id: String
    let payload: [String: Any]
}
