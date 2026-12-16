import Foundation

/// Luna's client for the machine: one method per route Luna uses, and the event stream.
/// Every call carries the token as `Authorization: Bearer`; errors come back as `MachineError`
/// in the machine's own words.
public struct MachineClient: Sendable {
    /// Where it talks to, or why the address set can't be used (then nothing is sent).
    public private(set) var endpoint: Result<MachineEndpoint, MachineEndpoint.Problem>
    let tokens: @Sendable (MachineEndpoint) -> String?
    /// Where this Mac's machine keeps its token, for the words; nil when this build can't read it.
    let tokenPath: String?
    let transport: any MachineTransport
    /// How long a request waits, and how long a write the machine does while we wait (a merge, a
    /// push, a task's sandbox) may take before it is "no answer yet".
    static let timeout: TimeInterval = 30
    static let writeTimeout: TimeInterval = 180
    /// How long the event stream's headers may take; its lines have no timeout of their own.
    public var headerTimeout: Duration = .seconds(15)

    /// `tokens` is asked at each request, for the endpoint that request goes to.
    public init(endpoint: MachineEndpoint = .default,
                transport: any MachineTransport = MachineSession(),
                tokenPath: String? = MachineToken.path(home: FileManager.default.homeDirectoryForCurrentUser).path,
                tokens: @escaping @Sendable (MachineEndpoint) -> String? = { MachineToken.read(for: $0) }) {
        self.endpoint = .success(endpoint)
        self.transport = transport
        self.tokenPath = tokenPath
        self.tokens = tokens
    }

    /// A client for the machine on this Mac, with its one token: it has none for any other host.
    public init(transport: any MachineTransport, tokenPath: String, token: @escaping @Sendable () -> String?) {
        self.init(transport: transport, tokenPath: tokenPath, tokens: { $0.isLoopback ? token() : nil })
    }

    /// The same client at another address.
    public func at(_ endpoint: Result<MachineEndpoint, MachineEndpoint.Problem>) -> MachineClient {
        var moved = self
        moved.endpoint = endpoint
        return moved
    }

    /// "127.0.0.1:4318", for the words of an error.
    public var label: String { (try? endpoint.get().label) ?? MachineEndpoint.default.label }

    // MARK: Machine

    /// Whether the machine can work, and the folder it sees. A 503 is an answer too.
    public func health() async throws -> MachineHealth {
        try await send("GET", "/health", accept: [200, 503])
    }

    /// Whether something is there.
    public enum Reach: Equatable, Sendable {
        case answers
        /// Nothing listens.
        case silent
        /// It couldn't be told.
        case unknown
    }

    /// Whether anything answers at the address, asked without the token: a refusal is an answer.
    public func answers(within limit: Duration) async -> Reach {
        guard case .success(let endpoint) = endpoint else { return .unknown }
        var request = URLRequest(url: endpoint.url.appending(path: "/health"))
        request.httpMethod = "GET"
        let asked = request
        do {
            _ = try await Self.within(limit) { [transport] in try await transport.data(for: asked) }
            return .answers
        } catch let error as URLError {
            return [.cannotConnectToHost, .cannotFindHost].contains(error.code) ? .silent : .unknown
        } catch {
            return .unknown
        }
    }

    /// Changes when the token does, and says nothing else of it: another one each launch.
    public var tokenFingerprint: Int? {
        guard case .success(let endpoint) = endpoint, let token = tokens(endpoint) else { return nil }
        var hasher = Hasher()
        hasher.combine(token)
        return hasher.finalize()
    }

    // MARK: The PR inbox

    public func prs() async throws -> PrSnapshot { try await send("GET", "/github/prs") }
    public func refreshPRs() async throws -> PrSnapshot { try await send("POST", "/github/prs/refresh", body: Empty(), wait: Self.writeTimeout) }
    public func allPRs() async throws -> PrSnapshot { try await send("GET", "/github/prs/all") }
    /// Starts a poll of every repo; the list as it stands now, the fresh one by the stream.
    public func refreshAllPRs() async throws -> PrSnapshot { try await send("POST", "/github/prs/all/refresh", body: Empty(), accept: [202]) }

    /// Merges the repo's way and deletes the branch; 409 `not_ready` unless it's ready to merge.
    public func merge(repo: String, number: Int) async throws {
        let _: Flag = try await send("POST", prPath(repo, number, "merge"), body: Empty(), wait: Self.writeTimeout)
    }

    /// Closes without merging; the branch stays.
    public func close(repo: String, number: Int) async throws {
        let _: Flag = try await send("POST", prPath(repo, number, "close"), body: Empty(), wait: Self.writeTimeout)
    }

    /// Starts a PR task (ci_fix, review, address) on the machine; the task it made.
    public func startTask(repo: String, number: Int, route: PrTaskRoute) async throws -> MachineTask {
        try await send("POST", prPath(repo, number, "actions"), body: ["action": route.rawValue], accept: [201], wait: Self.writeTimeout)
    }

    // MARK: One PR on demand

    public func detail(repo: String, number: Int) async throws -> PrDetail { try await send("GET", prPath(repo, number)) }

    public func ready(repo: String, number: Int) async throws {
        let _: Flag = try await send("POST", prPath(repo, number, "ready"), body: Empty(), wait: Self.writeTimeout)
    }

    /// The open PR of a branch, or nil.
    public func lookup(repo: String, branch: String) async throws -> PrLink? {
        let found: Lookup = try await send("GET", "/github/prs/lookup", query: ["repo": repo, "branch": branch])
        return found.pr
    }

    public func search(repo: String, kind: IssueKind, query: String) async throws -> [IssueHit] {
        let found: Search = try await send("GET", "/github/search", query: ["repo": repo, "kind": kind.rawValue, "q": query])
        return found.items
    }

    // MARK: Tasks

    /// Every task; one this build can't read is named, and the rest still read.
    public func tasks() async throws -> TaskList {
        let (items, response): ([Failable], HTTPURLResponse) = try await exchange("GET", "/tasks", query: [:], body: Optional<Empty>.none)
        let seqs = items.compactMap(\.seq)
        // The seq of the snapshot the list was read in, when the machine says it; else the newest of its rows.
        let said = response.value(forHTTPHeaderField: "X-Luna-Seq").flatMap { Int($0) }
        return TaskList(tasks: items.compactMap(\.task), unreadable: items.compactMap { $0.task == nil ? $0.id ?? "?" : nil },
                        newest: said ?? (seqs.count == items.count ? seqs.max() ?? 0 : nil))
    }

    /// The same, given up as `noAnswer` after `limit`, its whole answer included.
    public func tasks(within limit: Duration) async throws -> TaskList {
        do { return try await Self.within(limit) { try await tasks() } }
        catch is URLError { throw MachineError.noAnswer }
    }

    /// One task as it stands now.
    public func task(_ id: String) async throws -> MachineTask {
        let detail: Detail = try await send("GET", taskPath(id))
        return detail.task
    }

    /// The review a task's post sends: the one on its newest approved ship gate, read as the machine
    /// reads it. Nil when the task lists none.
    public func approvedReview(task id: String) async throws -> ReviewDraft? {
        let detail: Approvals = try await send("GET", taskPath(id))
        return detail.approvals?.last { $0.kind == "awaiting_ship" && $0.decision == "approved" }?.review
    }

    private struct Approvals: Decodable {
        struct Approval: Decodable {
            let kind: String
            let decision: String?
            let review: ReviewDraft?
            enum CodingKeys: String, CodingKey { case kind, decision, requested }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                kind = try c.decode(String.self, forKey: .kind)
                decision = try c.decodeIfPresent(String.self, forKey: .decision)
                // The same shape as a gate's, so it is read the same way.
                review = MachineTask.Gate.review(in: c, forKey: .requested)
            }
        }
        let approvals: [Approval]?
    }

    /// Answers what a task waits on (a review's Post is `approved`). `gate` is the gate that was
    /// shown: the machine refuses (409 `stale_gate`) when it isn't the open one any more.
    /// `edits` are what the person changed in a review before posting it; they ride only on an approval.
    public func decide(task id: String, _ decision: TaskDecision, comment: String? = nil, gate: String? = nil, edits: ReviewEdits? = nil) async throws -> MachineTask {
        struct Body: Encodable { let decision: String; let comment: String?; let gate: String?; let edits: ReviewEdits? }
        return try await send("POST", taskPath(id, "decision"), body: Body(decision: decision.rawValue, comment: comment, gate: gate, edits: decision == .approved ? edits : nil), wait: Self.writeTimeout)
    }

    /// Runs a stage paused on a usage limit again.
    public func resume(task id: String) async throws -> MachineTask {
        try await send("POST", taskPath(id, "resume"), body: Empty(), wait: Self.writeTimeout)
    }

    /// Stops a running or paused stage; the task then waits for you.
    public func abort(task id: String) async throws -> MachineTask {
        try await send("POST", taskPath(id, "abort"), body: Empty(), wait: Self.writeTimeout)
    }

    /// Ends a task, with one of the machine's archive reasons.
    public func archive(task id: String, reason: String) async throws -> MachineTask {
        try await send("POST", taskPath(id, "archive"), body: ["reason": reason], wait: Self.writeTimeout)
    }

    private func taskPath(_ id: String, _ tail: String? = nil) -> String {
        let base = "/tasks/\(id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id)"
        return tail.map { "\(base)/\($0)" } ?? base
    }

    private struct Detail: Decodable { let task: MachineTask }
    private struct Failable: Decodable {
        let id: String?
        let task: MachineTask?
        let seq: Int?
        private struct Named: Decodable { let id: String? }
        private struct Numbered: Decodable { let seq: Int? }
        init(from decoder: Decoder) throws {
            task = try? MachineTask(from: decoder)
            id = task?.id ?? (try? Named(from: decoder))?.id
            seq = task?.seq ?? (try? Numbered(from: decoder))?.seq
        }
    }

    // MARK: The stream

    /// The `/events` stream as Luna's messages, until it ends or the task is cancelled. With `since`
    /// the machine first replays every task change after that seq, then says `ready`.
    public func events(since: Int? = nil) async throws -> AsyncThrowingStream<StreamMessage, Error> {
        let events = try await serverEvents("/events", query: since.map { ["since": String($0)] } ?? [:])
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await event in events { continuation.yield(StreamMessage.read(event)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Any event stream of the machine's, until it ends or the task is cancelled.
    func serverEvents(_ path: any MachineRoute, query: [String: String] = [:], headers more: [String: String] = [:]) async throws -> AsyncThrowingStream<ServerSentEvent, Error> {
        var request = try request("GET", path, query: query, body: Optional<Empty>.none, accept: "text/event-stream")
        for (name, value) in more { request.setValue(value, forHTTPHeaderField: name) }
        let (response, lines): (HTTPURLResponse, AsyncThrowingStream<String, Error>)
        do {
            (response, lines) = try await self.headers(for: request)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw MachineError.unreachable(String(describing: error), at: label)
        }
        guard response.statusCode == 200 else {
            throw response.statusCode == 401 ? MachineError.unauthorized : MachineError.api(status: response.statusCode, code: "stream", message: "The Harness refused the event stream (\(response.statusCode)).")
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                var parser = ServerSentEventParser()
                do {
                    for try await line in lines {
                        if let event = parser.feed(line) { continuation.yield(event) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// A route's answer as bytes (an artifact, whole or a range of it).
    func bytes(_ path: any MachineRoute, query: [String: String] = [:], headers more: [String: String] = [:], wait: TimeInterval = MachineClient.timeout) async throws -> (Data, HTTPURLResponse) {
        var request = try request("GET", path, query: query, body: Optional<Empty>.none, accept: "*/*")
        for (name, value) in more { request.setValue(value, forHTTPHeaderField: name) }
        return try await answer(request, accept: [200, 206], wait: wait)
    }

    // MARK: Plumbing

    /// The stream's status and lines, or an error when the headers take longer than `headerTimeout`.
    private func headers(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        let transport = transport
        return try await Self.within(headerTimeout) { try await transport.lines(for: request) }
    }

    /// The work's answer, or `URLError.timedOut` when it takes longer than `limit`.
    private static func within<T: Sendable>(_ limit: Duration, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: limit)
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    private struct Empty: Codable {}
    private struct Flag: Decodable {}
    private struct Lookup: Decodable { let pr: PrLink? }
    private struct Search: Decodable { let items: [IssueHit] }
    private struct APIError: Decodable {
        let error: String
        let message: String
        let current: WireValue?
        enum CodingKeys: String, CodingKey { case error, message, current }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            error = try c.decode(String.self, forKey: .error)
            message = try c.decode(String.self, forKey: .message)
            current = c.lenient(.current)
        }
    }

    /// What `GET /tasks` read, and the ids it couldn't.
    public struct TaskList: Equatable, Sendable {
        public let tasks: [MachineTask]
        public let unreadable: [String]
        /// The seq the list was read at, as the machine says it; else the highest in it, 0 for an empty
        /// one, nil when a task names none.
        public let newest: Int?
    }

    private func prPath(_ repo: String, _ number: Int, _ tail: String? = nil) -> String {
        let base = "/github/prs/\(repo)/\(number)"
        return tail.map { "\(base)/\($0)" } ?? base
    }

    /// A request of a route a domain's own file names. `path` is a `MachinePath`, or the plain text the
    /// routes above are written as.
    private func request<B: Encodable>(_ method: String, _ path: any MachineRoute, query: [String: String], body: B?, _ conditions: RequestConditions = .none, accept: String = "application/json") throws -> URLRequest {
        let endpoint: MachineEndpoint
        switch self.endpoint {
        case .success(let set): endpoint = set
        case .failure(let problem): throw MachineError.badEndpoint(problem)
        }
        guard let token = tokens(endpoint) else {
            if endpoint.isLoopback, let tokenPath { throw MachineError.noToken(path: tokenPath) }
            throw MachineError.noRemoteToken(at: endpoint.label)
        }
        guard let url = path.url(at: endpoint.url), let headers = conditions.headers,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw MachineError.unsendable }
        if !query.isEmpty {
            components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            // URLComponents leaves "+" as it is, and the machine reads a bare "+" as a space.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("notch", forHTTPHeaderField: "X-Luna-Client")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let body {
            request.httpBody = try JSONEncoder().encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    // What a domain's own file sends with: `send` for an answer, `perform` for none.

    func send<T: Decodable>(_ method: String, _ path: any MachineRoute, query: [String: String] = [:], accept: Set<Int> = [200]) async throws -> T {
        try await send(method, path, query: query, body: Optional<Empty>.none, accept: accept)
    }

    func send<T: Decodable, B: Encodable>(_ method: String, _ path: any MachineRoute, query: [String: String] = [:], body: B?, _ conditions: RequestConditions = .none, accept: Set<Int> = [200], wait: TimeInterval = MachineClient.timeout) async throws -> T {
        try await exchange(method, path, query: query, body: body, conditions, accept: accept, wait: wait).0
    }

    /// A request whose answer's body says nothing (204).
    func perform(_ method: String, _ path: any MachineRoute, query: [String: String] = [:], _ conditions: RequestConditions = .none, wait: TimeInterval = MachineClient.timeout) async throws {
        try await perform(method, path, query: query, body: Optional<Empty>.none, conditions, wait: wait)
    }

    func perform<B: Encodable>(_ method: String, _ path: any MachineRoute, query: [String: String] = [:], body: B?, _ conditions: RequestConditions = .none, wait: TimeInterval = MachineClient.timeout) async throws {
        _ = try await answer(request(method, path, query: query, body: body, conditions), accept: Set(200...299), wait: wait)
    }

    private func exchange<T: Decodable, B: Encodable>(_ method: String, _ path: any MachineRoute, query: [String: String], body: B?, _ conditions: RequestConditions = .none, accept: Set<Int> = [200], wait: TimeInterval = MachineClient.timeout) async throws -> (T, HTTPURLResponse) {
        let (data, response) = try await answer(request(method, path, query: query, body: body, conditions), accept: accept, wait: wait)
        do {
            return (try JSONDecoder().decode(T.self, from: data), response)
        } catch {
            throw MachineError.undecodable("\(T.self): \(error)")
        }
    }

    /// The answer when its status is one of `accept`, else the machine's refusal.
    private func answer(_ asked: URLRequest, accept: Set<Int>, wait: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        var request = asked
        request.timeoutInterval = wait
        let data: Data, response: HTTPURLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch let error as URLError where error.code == .timedOut {
            throw MachineError.noAnswer
        } catch {
            throw MachineError.unreachable(String(describing: error), at: label)
        }
        guard accept.contains(response.statusCode) else {
            let refusal = try? JSONDecoder().decode(APIError.self, from: data)
            // Every other 401 is the token's.
            if response.statusCode == 401, refusal?.error != "token_required" { throw MachineError.unauthorized }
            if let refusal {
                throw MachineError.api(status: response.statusCode, code: refusal.error, message: refusal.message, current: refusal.current)
            }
            throw MachineError.api(status: response.statusCode, code: "http_\(response.statusCode)", message: "The Harness answered \(response.statusCode).")
        }
        return (data, response)
    }
}

/// Where a request goes under the machine's address.
protocol MachineRoute: Sendable { func url(at base: URL) -> URL? }

/// A plain path, as the GitHub and task routes above are written.
extension String: MachineRoute {
    func url(at base: URL) -> URL? { base.appending(path: self) }
}

extension MachinePath: MachineRoute {
    func url(at base: URL) -> URL? {
        guard isUsable, var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        parts.percentEncodedPath += encoded
        return parts.url
    }
}
