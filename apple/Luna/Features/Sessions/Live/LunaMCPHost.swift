import Darwin
import Foundation
import Network
import Security

/// Luna's own MCP server for one Claude run, as PandaCode's `mcp_host.rs`
/// serves its tools: HTTP on 127.0.0.1, a random port, a fresh token, and
/// only while the run lives. It carries what the `luna` mod gave a session
/// before Luna ran its own without it: the board's ticket tools (a ticket's
/// run only) and `notify`. They report and propose, they never decide: what
/// goes outside goes from the user's click (docs/notch/HARNESS.md, `ProposalDesk`).
final class LunaMCPHost: @unchecked Sendable {
    struct ToolResult: Sendable {
        var text: String
        var isError = false
    }

    /// A tool call: the tool's name and its arguments as JSON.
    typealias Call = @Sendable (_ name: String, _ argumentsJSON: String) async -> ToolResult

    /// The bearer token Claude sends; nothing else is answered.
    let token: String
    private let hasTicket: Bool
    /// A coordinator or a thread (Labs: Session tools): what more it lists.
    private let role: Role
    /// Whether the session tools (Labs) are on, read at each list and call:
    /// off, `needs_you` and the rest are as if never built.
    private let sessionTools: @Sendable () async -> Bool
    /// Whether the machine keeps the tickets (Labs: both flags), read the same way: on, the list is the
    /// same for every session, bound to a ticket or not (`SessionToolList`).
    private let machineTools: @Sendable () async -> Bool
    private let call: Call
    private let bound: Bool
    private let lock = NSLock()
    /// The process started for it, and the one of its processes that spoke first: the agent itself. What the
    /// agent runs later is another.
    private var child: pid_t?
    private var speaker: pid_t?
    private var file: URL?
    /// How long a request waits for its process to be known.
    static let bindingWait: Duration = .seconds(2)
    private let queue = DispatchQueue(label: "dev.higoralves.Luna.mcp")
    private var listener: NWListener?
    private(set) var port: UInt16 = 0
    private var started = false

    /// A request bigger than this is not a tool call.
    static let requestLimit = 1 << 20
    /// Headers longer than this are not Claude's or Codex's.
    static let headerLimit = 16 << 10
    /// Connections open at once; the agent makes one or two.
    static let connectionLimit = 8
    /// A connection that has not sent a whole request by then is closed.
    static let requestDeadline: Duration = .seconds(10)
    private var open = 0

    /// Labs' Session tools, as the main actor holds them.
    static let liveSessionTools: @Sendable () async -> Bool = { await MainActor.run { FeatureFlags.shared.isOn(.sessionsPro) } }

    /// A run's place among a coordinator's sessions (`ThreadReports.roleEnvironment`), read from its environment.
    enum Role: String, Sendable {
        case none, coordinator, thread

        init(environment: [String: String]) {
            self = environment["LUNA_ROLE"].flatMap(Role.init(rawValue:)) ?? .none
        }
    }

    /// The two flags `SessionToolList` needs.
    static let liveMachineTools: @Sendable () async -> Bool = { await MainActor.run { SessionToolDesk.isOn() } }

    /// `bound`: only the process it is started for is answered (`bind(child:)`), whoever has the token.
    init(hasTicket: Bool, role: Role = .none, bound: Bool = false, sessionTools: @escaping @Sendable () async -> Bool = LunaMCPHost.liveSessionTools,
         machineTools: @escaping @Sendable () async -> Bool = LunaMCPHost.liveMachineTools, call: @escaping Call) {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        token = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        self.hasTicket = hasTicket
        self.role = role
        self.bound = bound
        self.sessionTools = sessionTools
        self.machineTools = machineTools
        self.call = call
    }

    /// Where it listens.
    var url: String { "http://127.0.0.1:\(port)/mcp" }

    /// What that file says.
    var claudeConfig: String {
        ModBridge.json(["mcpServers": ["luna": ["type": "http", "url": "http://127.0.0.1:\(port)/mcp",
                                                "headers": ["Authorization": "Bearer \(token)"]]]])
    }

    // MARK: - Its process

    /// The process it is for, once it runs.
    func bind(child pid: pid_t) { lock.withLock { if child == nil, pid > 0 { child = pid } } }

    /// Whether the request from `port` is its process's.
    private func isMine(port remote: UInt16?) async -> Bool {
        guard bound else { return true }
        guard let remote else { return false }
        let deadline = ContinuousClock.now + Self.bindingWait
        var root = lock.withLock { child }
        while root == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
            root = lock.withLock { child }
        }
        guard let root else { return false }
        if let speaker = lock.withLock({ speaker }) { return PeerProcess.owns(speaker, local: remote, remote: port) }
        guard let owner = ([root] + PeerProcess.descendants(of: root)).first(where: { PeerProcess.owns($0, local: remote, remote: port) }) else { return false }
        return lock.withLock {
            if speaker == nil { speaker = owner }
            return speaker == owner
        }
    }

    // MARK: - Its address

    /// The variables that keep a run's calls here out of any proxy, added to what it has or would inherit.
    nonisolated static func noProxy(_ extra: [String: String], base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        Dictionary(uniqueKeysWithValues: ["NO_PROXY", "no_proxy"].map { key in
            let had = extra[key] ?? base[key] ?? ""
            let all = had.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            return (key, all.contains("*") || all.contains("127.0.0.1") ? had : had.isEmpty ? "127.0.0.1" : had + ",127.0.0.1")
        })
    }

    // MARK: - Its config

    private static var folder: URL { FileManager.default.temporaryDirectory.appending(path: "luna-mcp") }

    /// What Claude's `--mcp-config` names: a file only this user reads, with the token that is in no argv (`ps`
    /// shows those). It goes once its process has spoken, or with the server.
    func configFile() throws -> URL {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = Self.folder.appending(path: "\(port)-\(UUID().uuidString).json")
        let fd = Darwin.open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do { try handle.write(contentsOf: Data(claudeConfig.utf8)) } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        lock.withLock { file = url }
        return url
    }

    private func removeConfig() {
        guard let url = lock.withLock({ () -> URL? in defer { file = nil }; return file }) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// Files a Luna that was killed left behind, at launch.
    static func sweep() { try? FileManager.default.removeItem(at: folder) }

    /// Listens on the loopback interface; returns once the port is known.
    func start() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            // State changes arrive on `queue`, one at a time: `started` needs no lock.
            listener.stateUpdateHandler = { [weak self] state in
                guard let self, !self.started else { return }
                switch state {
                case .ready:
                    self.started = true
                    self.port = listener.port?.rawValue ?? 0
                    done.resume()
                case .failed(let error):
                    self.started = true
                    done.resume(throwing: error)
                case .cancelled:
                    self.started = true
                    done.resume(throwing: CancellationError())
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        removeConfig()
        listener?.cancel()
        listener = nil
    }

    // MARK: - HTTP

    /// Runs on `queue`: `open` is counted there only. Past the limit, or
    /// past the deadline without a whole request, a connection is closed.
    private func serve(_ connection: NWConnection) {
        guard open < Self.connectionLimit else { return connection.cancel() }
        open += 1
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                guard let self else { return }
                queue.async { self.open -= 1 }
            default: break
            }
        }
        connection.start(queue: queue)
        let deadline = Double(Self.requestDeadline.components.seconds)
        let whole = Whole()
        // The deadline is for the request: a tool call that waits on the user (`needs_you`) keeps its connection.
        queue.asyncAfter(deadline: .now() + deadline) { if !whole.value, connection.state != .cancelled { connection.cancel() } }
        receive(connection, Data(), whole)
    }

    /// Whether a connection's request came whole; read and set on `queue` only.
    private final class Whole: @unchecked Sendable { var value = false }

    private func receive(_ connection: NWConnection, _ sofar: Data, _ whole: Whole) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, complete, error in
            guard let self else { return connection.cancel() }
            var buffer = sofar
            if let data { buffer.append(data) }
            switch Self.parse(buffer, token: self.token) {
            case .request(let request):
                whole.value = true
                Task { await self.respond(to: request, on: connection) }
            case .unauthorized:
                self.reply(401, "{}", on: connection)
            case .bad:
                self.reply(400, "{}", on: connection)
            case .incomplete:
                if error != nil || complete { connection.cancel() } else { self.receive(connection, buffer, whole) }
            }
        }
    }

    struct Request: Equatable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
    }

    enum Parsed: Equatable {
        case incomplete, bad, unauthorized
        case request(Request)
    }

    /// What `data` holds so far. The token is checked as soon as the headers
    /// are whole, before any body is waited for; a length that is not a
    /// number from 0 to `requestLimit`, or headers past `headerLimit`, is bad.
    static func parse(_ data: Data, token: String) -> Parsed {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else {
            return data.count > headerLimit ? .bad : .incomplete
        }
        guard end.lowerBound <= headerLimit else { return .bad }
        let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let start = lines.first?.split(separator: " ") ?? []
        guard start.count >= 2 else { return .bad }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard same(headers["authorization"] ?? "", "Bearer \(token)") else { return .unauthorized }
        guard let length = Int(headers["content-length"] ?? "0"), (0...requestLimit).contains(length) else { return .bad }
        let body = data[end.upperBound...]
        guard body.count >= length else { return .incomplete }
        return .request(Request(method: String(start[0]), path: String(start[1]), headers: headers, body: Data(body.prefix(length))))
    }

    private func reply(_ status: Int, _ body: String, on connection: NWConnection) {
        let reason = [200: "OK", 202: "Accepted", 401: "Unauthorized", 404: "Not Found", 405: "Method Not Allowed", 400: "Bad Request"][status] ?? "OK"
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
    }

    private func respond(to request: Request, on connection: NWConnection) async {
        var remote: UInt16?
        if case .hostPort(_, let port) = connection.endpoint { remote = port.rawValue }
        guard await isMine(port: remote) else { return reply(401, "{}", on: connection) }
        removeConfig()
        let (status, body) = await answer(request)
        reply(status, body, on: connection)
    }

    /// The status and body for one request.
    func answer(_ request: Request) async -> (Int, String) {
        guard Self.same(request.headers["authorization"] ?? "", "Bearer \(token)") else { return (401, "{}") }
        guard request.path == "/mcp" else { return (404, "{}") }
        guard request.method == "POST" else { return (405, "{}") }
        guard let message = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any],
              let method = message["method"] as? String else { return (400, "{}") }
        // A notification is acknowledged, never answered.
        guard let id = message["id"] else { return (202, "") }
        let params = message["params"] as? [String: Any] ?? [:]
        switch method {
        case "initialize":
            return (200, Self.reply(id, result: [
                "protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18",
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "luna", "version": "1"],
            ]))
        case "ping":
            return (200, Self.reply(id, result: [:]))
        case "tools/list":
            return (200, Self.reply(id, result: ["tools": await listed()]))
        case "tools/call":
            let name = params["name"] as? String ?? ""
            guard await listed().contains(where: { $0["name"] as? String == name }) else {
                return (200, Self.reply(id, error: (-32602, "No tool named \(name).")))
            }
            let result = await call(name, ModBridge.json(params["arguments"] as? [String: Any] ?? [:]))
            return (200, Self.reply(id, result: ["content": [["type": "text", "text": result.text]], "isError": result.isError]))
        default:
            return (200, Self.reply(id, error: (-32601, "Luna has no \(method).")))
        }
    }

    private func listed() async -> [[String: Any]] {
        Self.tools(ticket: hasTicket, sessionTools: await sessionTools(), machineTools: await machineTools(), role: role)
    }

    private static func reply(_ id: Any, result: [String: Any]) -> String {
        ModBridge.json(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private static func reply(_ id: Any, error: (code: Int, message: String)) -> String {
        ModBridge.json(["jsonrpc": "2.0", "id": id, "error": ["code": error.code, "message": error.message]])
    }

    /// Compared in constant time: how long it takes says nothing of the token.
    static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    // MARK: - The tools (the mod's, word for word)

    /// What a run lists: the ticket tools for a ticket's run, `notify`, and
    /// with the session tools (Labs) what an agent may ask of you, and with
    /// the machine's tickets what it may read, report and propose.
    static func tools(ticket: Bool, sessionTools: Bool = false, machineTools: Bool = false, role: Role = .none) -> [[String: Any]] {
        var tools: [[String: Any]] = []
        // With the machine's tickets any session may come to hold one, so its tools are always there.
        if ticket || machineTools {
            tools += [
                ["name": "task_read",
                 "description": "Read the Luna board ticket this session was started for: its title, notes, subtasks and recent comments.",
                 "inputSchema": ["type": "object", "properties": [:]]],
                ["name": "task_comment",
                 "description": "Post a comment on the Luna board ticket this session works on, for the user to read on the board. "
                    + "Use it to say where things stand: what was done, what is next, what you need. Markdown; a few short paragraphs or a list.",
                 "inputSchema": ["type": "object", "properties": ["body": ["type": "string", "description": "The comment, in Markdown."]],
                                 "required": ["body"]]],
                ["name": "task_status",
                 "description": "Tell the Luna board where this ticket stands. waitingOnYou or blocked puts a \"Waiting on you\" frame on the ticket; "
                    + "say why in reason. phase names the step of your workflow. This never approves, answers or moves anything.",
                 "inputSchema": ["type": "object", "required": ["state"], "properties": [
                    "state": ["type": "string", "enum": ["working", "waitingOnYou", "blocked", "done", "failed"]],
                    "reason": ["type": "string", "description": "Why it waits or is blocked, in a sentence."],
                    "phase": ["type": "string", "description": "The workflow step, e.g. plan, implement, qa."]]]],
                ["name": "task_check",
                 "description": "Tick (or untick) one of the Luna ticket's subtasks, by its position from 0.",
                 "inputSchema": ["type": "object", "properties": ["index": ["type": "number"], "done": ["type": "boolean"]],
                                 "required": ["index"]]],
            ]
        }
        tools.append(["name": "notify",
                      "description": "Show a short message to the user in Luna, the companion that lives in the notch of their Mac. "
                        + "Use it when a long task finishes or when you need the user and they may not be watching the terminal. "
                        + "One or two plain sentences; it is not a substitute for your reply.",
                      "inputSchema": ["type": "object", "required": ["message"],
                                      "properties": ["message": ["type": "string", "description": "What the user should read in the notch."]]]])
        if sessionTools { tools += askTools + LivePages.tools }
        if machineTools { tools += SessionToolList.tools }
        // A coordinator's tools, or a thread's (`CoordinatorTools`): by its role, only with the session tools.
        if sessionTools, role == .coordinator { tools += CoordinatorTools.coordinatorTools }
        if sessionTools, role == .thread { tools += CoordinatorTools.threadTools }
        return tools
    }

    /// Every tool Luna may list, whatever the run: none of them asks for a permission card.
    static var allNames: Set<String> {
        Set((tools(ticket: true, sessionTools: true, machineTools: true, role: .coordinator) + CoordinatorTools.threadTools).compactMap { $0["name"] as? String })
    }

    /// What an agent may ask of the user (Labs: Session tools). They ask,
    /// they never decide: nothing here approves, answers or starts anything.
    static var askTools: [[String: Any]] { [
        ["name": "needs_you",
         "description": "Put a step only the user can do in their Needs you, in Luna (the notch's Inbox and the session window): "
            + "signing in somewhere, plugging in a device, a decision that is theirs. The call waits until they mark it done or not now "
            + "(up to 5 minutes), then says which; if it is still open by then, you'll be told when it's done. "
            + "At most 3 open at once. This never approves, answers or starts anything.",
         "inputSchema": ["type": "object", "required": ["title", "why"], "properties": [
            "title": ["type": "string", "description": "The step, in a few words: \"Sign in to Sentry in your browser\"."],
            "why": ["type": "string", "description": "Why you need it, in a sentence."]]]],
        ["name": "secret_request",
         "description": "Ask the user, in Luna, for a secret this session needs (an API token, a password) as an environment variable. "
            + "They type it into Luna, never into this conversation; it is in your environment from your next turn on, and you learn "
            + "only whether it was given or refused, never the value. Never print it or write it to a file. The call waits for their "
            + "answer (up to 5 minutes). Names Luna or the system use (ANTHROPIC_*, OPENAI_*, GH_*, PATH, HOME…) are refused.",
         "inputSchema": ["type": "object", "required": ["name", "why"], "properties": [
            "name": ["type": "string", "description": "The variable's name, in capitals: SENTRY_AUTH_TOKEN."],
            "why": ["type": "string", "description": "What you need it for, in a sentence."]]]],
    ] }
}
