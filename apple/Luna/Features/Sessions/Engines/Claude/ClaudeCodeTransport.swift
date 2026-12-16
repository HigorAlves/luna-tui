import Foundation
import LunaRuntime

/// A Claude Code session Luna started: a run (`ClaudeRun`, one `claude -p`
/// process) per turn, each resuming the session by id, as PandaCode does.
/// Between turns no process is left. A model, mode or effort change is the
/// next run's flags, and reaches a live run as a control request.
final class ClaudeCodeTransport: AgentTransport, @unchecked Sendable {
    let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation
    private let cwd: URL
    private let lock = NSLock()
    private var permissionMode: String
    private var sessionId: String?
    private var model: String?
    private var effort: String?
    private var run: ClaudeRun?
    private var executable: (url: URL, path: String?)?
    private let locate: Locate?
    private let startupDeadline: Duration
    private var extraEnvironment: [String: String] = [:]
    /// The session's own deny rules (`ClaudeStream.arguments(denied:)`): in
    /// every run's arguments, so a warm spare made without them never matches.
    private var denied: [String] = []
    private var closed = false
    /// Each run asks what fills its context as it starts (Labs: Session tools).
    private var asksContext = false
    private let hold: Hold
    private let release: Release
    /// Requests held for the user, by Claude's request id: the hold, and its run.
    private var holds: [String: (token: UUID, run: ObjectIdentifier)] = [:]
    /// The next turn's process, started early; nil in the test host.
    private let warm: ClaudeWarmPool?
    /// Runs launched so far: a spare made after launch N serves launch N + 1 only.
    private var launches = 0
    /// A queued message is about to start the next turn: no spare is made for it.
    private var turnComing = false
    /// Who pays: the sign-in, or a · API key read for each spawn.
    private var billing: AgentBilling = .subscription
    private let keys: HarnessCredentials.KeyLookup
    /// Whether the machine's tools are on as a run is launched: it is then kept from the machine's secrets
    /// (`SessionToolList.denied`), and has the tools; launched without the rule, it has none of them.
    private let guards: @Sendable () -> Bool
    /// The session's secrets: the lookup, and what it said for the spawn about to happen.
    private var secretsLookup: (@Sendable () async -> [String: String])?
    private var sessionSecrets: [String: String] = [:]

    /// Puts a permission request in front of the user: `HookServer`'s queue,
    /// the notch's card and the window's. Returns the hold, for a withdrawal.
    typealias Hold = @Sendable (ClaudePermission, _ cwd: String, HookServer.StreamReply) async -> UUID?
    /// Takes a hold off the queue. Synchronous on the main thread, so a
    /// session closed there leaves no card up and the queue behind it moves.
    typealias Release = @Sendable (UUID) -> Void

    static func hookServer(_ server: HookServer = .shared) -> Hold { { ask, cwd, reply in
        await MainActor.run { server.processPermissionRequest(reply: .stream(reply), payload: ask.payload(cwd: cwd)) }
    } }
    static func hookServerRelease(_ server: HookServer = .shared) -> Release { { token in
        if Thread.isMainThread { MainActor.assumeIsolated { server.cancelStream(token) } }
        else { Task { @MainActor in server.cancelStream(token) } }
    } }

    /// Where `claude` is; the login shell answers when none is given (tests give one).
    typealias Locate = @Sendable () async -> URL?

    init(cwd: URL, resume: String? = nil, permissionMode: String = "default", model: String? = nil,
         locate: Locate? = nil, startupDeadline: Duration = .seconds(90),
         hold: @escaping Hold = ClaudeCodeTransport.hookServer(), release: @escaping Release = ClaudeCodeTransport.hookServerRelease(),
         warm: ClaudeWarmPool? = HookServer.isTestHost ? nil : .shared,
         keys: @escaping HarnessCredentials.KeyLookup = HarnessCredentials.live,
         guards: @escaping @Sendable () -> Bool = { OutsideTools.isOffered }) {
        self.guards = guards
        (events, continuation) = AsyncStream.makeStream(of: AgentEvent.self)
        self.cwd = cwd; self.sessionId = resume; self.permissionMode = permissionMode; self.model = model
        self.locate = locate; self.startupDeadline = startupDeadline
        self.hold = hold; self.release = release; self.warm = warm; self.keys = keys
    }

    func setBilling(_ billing: AgentBilling) -> Bool {
        // Claude Code takes only Anthropic's key.
        guard billing == .subscription || billing == .apiKey(.claude) else { return false }
        lock.withLock { self.billing = billing }
        return true
    }

    /// The key for the spawn about to happen, read now and dropped after it;
    /// nil on the sign-in. Throws while the key rests or isn't set up.
    private func secret() async throws -> String? {
        let lookup = lock.withLock { secretsLookup }
        let given = await lookup?() ?? [:]
        lock.withLock { sessionSecrets = given }
        guard let provider = lock.withLock({ billing.provider }) else { return nil }
        return try await keys(provider)
    }

    func setEnvironment(_ environment: [String: String]) {
        lock.withLock { extraEnvironment = environment }
    }

    func setSecrets(_ lookup: @escaping @Sendable () async -> [String: String]) {
        lock.withLock { secretsLookup = lookup }
    }

    func deny(_ rules: [String]) -> Bool {
        lock.withLock { denied = rules }
        return true
    }

    struct NotFound: LocalizedError {
        var errorDescription: String? { "Claude Code is not installed. Install it, then try again." }
    }

    /// Finds `claude`; the first message starts the first run.
    func start() async throws {
        let found: (url: URL?, path: String?)
        if let locate { found = (await locate(), nil) }
        else { found = await LoginShell.locate(AgentKind.claudeCode.tool, fallbacks: AgentKind.claudeCode.fallbacks) }
        guard let url = found.url else { throw NotFound() }
        lock.withLock { executable = (url, found.path) }
    }

    /// A new turn; while one runs, the message joins it.
    func send(_ text: String) async throws {
        if await steer(text, id: UUID()) { return }
        try await begin(prompt: text)
    }

    /// A new turn with images as content blocks; a turn under way takes the words and the files' paths.
    func send(_ text: String, images: [URL]) async throws {
        guard !images.isEmpty else { return try await send(text) }
        if await steer(text + SessionImages.footer(images), id: UUID()) { return }
        try await begin(prompt: text, images: images)
    }

    func answer(form id: String, _ answer: McpForm.Answer) async { live?.answer(form: id, answer) }

    func steer(_ text: String, id: UUID) async -> Bool {
        live?.steer(text, id: id) ?? false
    }

    /// What the next run is launched with, and the key a spare must match:
    /// everything but the MCP server's address, which is the spare's own.
    private func nextLaunch(host: LunaMCPHost, secret: String?, guarded: Bool, configured: Bool = true) throws -> (launch: ClaudeRun.Launch, key: String, resume: String?) {
        // The key alone needs no file, and a probe's server never starts.
        let config = configured ? try host.configFile().path : ""
        return try lock.withLock {
            guard let executable else { throw NotFound() }
            let args = ClaudeStream.arguments(resume: sessionId, permissionMode: permissionMode, model: model, effort: effort,
                                              denied: SessionToolList.denied(denied + MCPServers.disallowed(MCPServersOff.read(.claudeCode)), kind: .claudeCode, on: guarded))
            let (launch, key) = Self.launch(executable: executable.url, path: executable.path, arguments: args, mcpConfig: config,
                                            cwd: cwd, extra: extraEnvironment, billing: billing, secret: secret,
                                            secrets: sessionSecrets)
            return (launch, key, sessionId)
        }
    }

    /// A run's command line, environment and the key a warm spare must
    /// match (`ClaudeWarmPool`). The secret is in the environment alone:
    /// never the arguments, and the match key carries the billing and a
    /// digest (`HarnessCredentials.fingerprint`), never the key.
    nonisolated static func launch(executable: URL, path: String?, arguments: [String], mcpConfig: String, cwd: URL,
                                   extra: [String: String], billing: AgentBilling, secret: String?,
                                   secrets: [String: String] = [:]) -> (ClaudeRun.Launch, key: String) {
        // A session's secrets first: Luna's own variables, and who pays, come after and win.
        let env = childEnvironment(path: path, extra: secrets.merging(extra) { $1 }, billing: billing, secret: secret)
        // Sorted: a dictionary's order differs between two equal ones, and a spare must match on content.
        let object: [String: Any] = ["exe": executable.path, "args": arguments, "cwd": cwd.path,
                                     "env": HarnessCredentials.redacted(env, digesting: Set(secrets.keys)), "billing": HarnessCredentials.fingerprint(billing, key: secret)]
        let key = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return (ClaudeRun.Launch(executable: executable, arguments: arguments + ["--mcp-config", mcpConfig], cwd: cwd, environment: env), key)
    }

    /// Luna's tools for a run, on a server that lives as long as it.
    func toolsHost(guarded: Bool, machineTools: @escaping @Sendable () async -> Bool = LunaMCPHost.liveMachineTools) -> LunaMCPHost {
        let ticket = lock.withLock { () -> (id: String, token: String)? in
            guard let id = extraEnvironment["LUNA_TASK"], let token = extraEnvironment["LUNA_TASK_TOKEN"],
                  !id.isEmpty, !token.isEmpty else { return nil }
            return (id, token)
        }
        let session: @Sendable () -> String? = { [weak self] in self?.lock.withLock { self?.sessionId } ?? nil }
        let role = lock.withLock { LunaMCPHost.Role(environment: extraEnvironment) }
        return LunaMCPHost(hasTicket: ticket != nil, role: role, bound: true, machineTools: { if guarded { await machineTools() } else { false } }, call: Self.lunaTools(ticket: ticket, session: session, cwd: cwd.path))
    }

    private func begin(prompt: String, images: [URL] = []) async throws {
        let epoch = lock.withLock { () -> Int in launches += 1; turnComing = false; return launches }
        let run: ClaudeRun, host: LunaMCPHost
        let guarded = guards()
        let probe = toolsHost(guarded: guarded)
        let credential = try await secret()
        let key = try nextLaunch(host: probe, secret: credential, guarded: guarded, configured: false).key
        if let spare = warm?.take(owner: ObjectIdentifier(self), key: key, epoch: epoch - 1), let warmHost = spare.host {
            host = warmHost
            run = ClaudeRun(process: spare.process, prompt: prompt, sessionId: lock.withLock { sessionId }, images: images,
                            startupDeadline: startupDeadline)
        } else {
            host = probe
            try await host.start()
            let next: (launch: ClaudeRun.Launch, key: String, resume: String?)
            do { next = try nextLaunch(host: host, secret: credential, guarded: guarded) } catch { host.stop(); throw error }
            run = ClaudeRun(next.launch, prompt: prompt, sessionId: next.resume, images: images, startupDeadline: startupDeadline)
        }
        run.onPermission = { [weak self, weak run] ask in
            guard let self, let run else { return }
            self.ask(ask, on: run)
        }
        run.onWithdrawn = { [weak self] id in self?.withdraw(id) }
        run.asksContext = lock.withLock { asksContext }
        lock.withLock { self.run = run }
        do { try run.start() } catch { host.stop(); throw error }
        host.bind(child: run.pid)
        Task { [weak self] in
            var finished = false, said = false
            for await event in run.events {
                guard let self else { return }
                if case .started(let id) = event { self.lock.withLock { self.sessionId = id } }
                if case .turnEnded = event { finished = true }
                if case .textDelta = event { said = true }
                self.continuation.yield(event)
            }
            host.stop()
            // A turn that ended well, with a reply: the next one's process starts now.
            if finished, said, !run.wasInterrupted { await self?.prewarm(after: epoch) }
            self?.lock.withLock { if self?.run === run { self?.run = nil } }
            self?.forget(run)
        }
    }

    /// What Luna's tools do: the ticket tools through the same handler as the
    /// socket's `/v1/tasks` (`HookServer.answerTask`), `notify` through the
    /// same event the mod's tool sent.
    static func lunaTools(ticket: (id: String, token: String)?, session: @escaping @Sendable () -> String?,
                          cwd: String, hooks: HookServer = .shared) -> LunaMCPHost.Call {
        { name, json in
            let args = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
            if name == "notify" {
                let message = args["message"] as? String ?? ""
                let id = session() ?? "unknown"
                await MainActor.run {
                    hooks.processEvent(name: "LunaNotify", payload: ["session_id": id, "cwd": cwd, "message": message])
                }
                return .init(text: "Shown in the notch.")
            }
            // What an agent asks of the user (Labs: Session tools): listed only while on.
            if LunaMCPHost.askTools.contains(where: { $0["name"] as? String == name }) {
                return await SessionAskDesk.call(name, json: json, agentSessionId: session())
            }
            // A Live page (Labs: Session tools): stored under Application Support, shown in Luna's sandboxed view.
            if name == "page_show" {
                return await LivePageStore.call(name, json: json, agentSessionId: session())
            }
            // A coordinator's or a thread's (Labs: Session tools): listed only by its role, while on.
            if CoordinatorTools.names.contains(name) {
                return await CoordinatorDesk.call(name, json: json, agentSessionId: session())
            }
            // With the machine's tickets (Labs): read, report on the ticket it holds, propose; listed only while on.
            if SessionToolList.added.contains(name) {
                return await SessionToolDesk.call(name, json: json, agentSessionId: session())
            }
            // Whose ticket it is, asked now: not who it was started for.
            if SessionToolList.own.contains(name), await SessionToolDesk.holdsTickets() {
                return await SessionToolDesk.call(name, json: json, agentSessionId: session())
            }
            guard let ticket, name.hasPrefix("task_"),
                  let action = ModBridge.TaskAction(rawValue: String(name.dropFirst("task_".count))) else {
                return .init(text: "This session wasn't started for a ticket.", isError: true)
            }
            var payload = args
            if action == .check, payload["done"] == nil { payload["done"] = true }
            let body = ModBridge.json(payload)
            let (status, reply) = await MainActor.run { () -> (Int, String) in
                let decoded = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] ?? [:]
                return HookServer.answerTask(id: ticket.id, action: action, token: ticket.token, payload: decoded)
            }
            guard status == 200 else {
                let error = ((try? JSONSerialization.jsonObject(with: Data(reply.utf8))) as? [String: Any])?["error"] as? String
                return .init(text: error ?? "Luna refused it.", isError: true)
            }
            switch action {
            case .read: return .init(text: reply)
            case .comment: return .init(text: "Posted on the ticket.")
            case .status: return .init(text: "The ticket shows it.")
            case .check: return .init(text: "Ticked.")
            }
        }
    }

    /// A queued message will start the next turn at once: the turn that just
    /// ended makes no spare, which would race it and never be adopted.
    func expectTurn() { lock.withLock { turnComing = true } }

    /// Whether a spare made after launch `epoch` could still serve the next one.
    private func spareWanted(after epoch: Int) -> Bool { !closed && !turnComing && launches == epoch }

    /// Starts the next turn's process and leaves it waiting in the pool.
    private func prewarm(after epoch: Int) async {
        guard let warm, ClaudeWarmPool.isOn(), lock.withLock({ spareWanted(after: epoch) }) else { return }
        // A key resting or gone since makes no spare: the next turn says why.
        let credential: String?
        do { credential = try await secret() } catch { return }
        let guarded = guards()
        let host = toolsHost(guarded: guarded)
        guard (try? await host.start()) != nil, let next = try? nextLaunch(host: host, secret: credential, guarded: guarded) else { host.stop(); return }
        let process = LineProcess(executable: next.launch.executable, arguments: next.launch.arguments,
                                  cwd: next.launch.cwd, environment: next.launch.environment)
        guard (try? process.run()) != nil else { host.stop(); return }
        host.bind(child: process.pid)
        let spare = ClaudeWarmPool.Spare(key: next.key, owner: ObjectIdentifier(self), epoch: epoch, process: process, host: host)
        // Put only while nothing launched or closed since, checked and put as
        // one step: a launch that came first went cold, and this spare would
        // only evict another session's.
        let kept = lock.withLock { () -> Bool in
            guard spareWanted(after: epoch) else { return false }
            warm.put(spare)
            return true
        }
        if !kept { process.stop(); host.stop() }
    }

    /// Holds a request for the user's click; the click is written back to this run.
    private func ask(_ ask: ClaudePermission, on run: ClaudeRun) {
        let reply = HookServer.StreamReply { [weak run] body in
            guard let decision = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] else { return }
            run?.answer(ask.requestId, body: decision)
        }
        let id = ObjectIdentifier(run)
        Task { [weak self, hold, release, cwd] in
            guard let token = await hold(ask, cwd.path, reply) else { return }
            // Closed while it was being held: it comes off at once.
            let kept = self?.lock.withLock { () -> Bool in
                guard !(self?.closed ?? true) else { return false }
                self?.holds[ask.requestId] = (token, id)
                return true
            } ?? false
            if !kept { release(token) }
        }
    }

    /// Claude no longer waits on it: off the card, nothing said.
    private func withdraw(_ requestId: String) {
        guard let held = lock.withLock({ holds.removeValue(forKey: requestId) }) else { return }
        release(held.token)
    }

    /// A run that ended leaves nothing on the card.
    private func forget(_ run: ClaudeRun) {
        let id = ObjectIdentifier(run)
        let tokens = lock.withLock { () -> [UUID] in
            let mine = holds.filter { $0.value.run == id }
            for key in mine.keys { holds[key] = nil }
            return mine.values.map(\.token)
        }
        tokens.forEach(release)
    }

    /// What the run puts on Luna's environment (an empty value takes one
    /// away, `LineProcess.environment`): the path, the ticket's variables,
    /// then who pays, last, so nothing before it can hand a key over.
    nonisolated static func childEnvironment(path: String?, extra: [String: String], billing: AgentBilling, secret: String?) -> [String: String] {
        var env: [String: String] = ["PATH": path ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "CI": "1"]
        // Luna started from inside a Claude Code session would pass these on, and a
        // claude that sees them believes it is a nested child: no transcript, no hooks.
        for key in ["CLAUDECODE", "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_CODE_ENTRYPOINT",
                    "CLAUDE_CODE_SSE_PORT", "CLAUDE_PID"] { env[key] = "" }
        for (key, value) in extra { env[key] = value }
        env.merge(LunaMCPHost.noProxy(extra)) { $1 }
        env.merge(HarnessCredentials.overrides(kind: .claudeCode, billing: billing, key: secret)) { $1 }
        return env
    }

    func setModel(_ model: String?) async throws {
        lock.withLock { self.model = model }
        live?.send { $0.setModel(model) }
    }

    func setEffort(_ effort: String?) async throws {
        lock.withLock { self.effort = effort }
        live?.send { $0.setEffort(effort) }
    }

    func setMode(_ mode: String) async throws {
        lock.withLock { self.permissionMode = mode }
        live?.send { $0.setPermissionMode(mode) }
    }

    private var live: ClaudeRun? { lock.withLock { run }.flatMap { $0.isLive ? $0 : nil } }

    /// Ends the turn under way; the session stays, and the next message resumes it.
    func interrupt() async { live?.interrupt() }

    func setAsksContext(_ on: Bool) { lock.withLock { asksContext = on } }

    func askContext() async { live?.send { $0.contextUsage() } }

    /// `stop_task` to the run that started it; none live, nothing to stop.
    func stopProcess(_ id: String) async -> Bool {
        guard let live else { return false }
        live.send { $0.stopTask(id) }
        return true
    }

    /// The session is closed: its run ends and the stream with it, and
    /// whatever it held comes off the queue now, not when the run's end is heard.
    func stop() {
        let (run, first, held) = lock.withLock { () -> (ClaudeRun?, Bool, [UUID]) in
            defer { closed = true; self.run = nil; holds = [:] }
            return (self.run, !closed, holds.values.map(\.token))
        }
        held.forEach(release)
        run?.stop()
        warm?.drop(owner: ObjectIdentifier(self))
        guard first else { return }
        continuation.yield(.exited(0))
        continuation.finish()
    }
}
