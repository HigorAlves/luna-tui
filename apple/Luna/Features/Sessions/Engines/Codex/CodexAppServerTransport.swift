import Foundation
import LunaRuntime

/// A Codex session Luna started: a run (`CodexRun`, one `codex app-server`
/// process) per turn, each resuming the thread by id, as PandaCode does.
/// Between turns no process is left; the mode's whole policy rides on every
/// turn. Rides the user's own `codex login` (~/.codex/auth.json), or for
/// Codex · API the user's OpenAI key, handed to this process alone through a
/// provider whose `env_key` names the variable (`HarnessCredentials`).
final class CodexAppServerTransport: AgentTransport, @unchecked Sendable {
    let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation
    private let cwd: URL
    private let lock = NSLock()
    private var threadId: String?
    /// The user's name for the thread, said to Codex before each turn.
    private var name: String?
    private var model: String?
    private var sandbox: String
    private var effort: String?
    private var skills: [AgentCommand] = []
    private var models: [AgentModel] = []
    private var run: CodexRun?
    private var located: (url: URL, path: String?, direct: Bool)?
    private let executable: URL?
    private let startupDeadline: Duration
    private var extraEnvironment: [String: String] = [:]
    private var closed = false
    private var launches = 0
    private let hold: Hold
    private let release: ClaudeCodeTransport.Release
    /// Requests held for the user, by Codex's request id.
    private var holds: [Int: (token: UUID, run: ObjectIdentifier)] = [:]
    /// Who pays: the sign-in, or a · API key read for each spawn.
    private var billing: AgentBilling = .subscription
    private let keys: HarnessCredentials.KeyLookup
    /// The session's secrets: the lookup, and what it said for this turn's spawn.
    private var secretsLookup: (@Sendable () async -> [String: String])?
    private var sessionSecrets: [String: String] = [:]

    /// Puts a request in front of the user: `HookServer`'s queue, the notch's
    /// card and the window's, as Claude's requests are.
    typealias Hold = @Sendable (CodexAsk, _ sessionId: String, _ cwd: String, HookServer.StreamReply) async -> UUID?

    static func hookServer(_ server: HookServer = .shared) -> Hold { { ask, session, cwd, reply in
        await MainActor.run {
            server.processPermissionRequest(reply: .stream(reply), payload: ask.payload(sessionId: session, cwd: cwd))
        }
    } }

    func setEnvironment(_ environment: [String: String]) {
        lock.withLock { extraEnvironment = environment }
    }

    func setSecrets(_ lookup: @escaping @Sendable () async -> [String: String]) {
        lock.withLock { secretsLookup = lookup }
    }

    /// `executable` stands in for `codex app-server` itself (tests give a script).
    init(cwd: URL, resume: String? = nil, model: String? = nil, sandbox: String = "workspace-write", executable: URL? = nil,
         startupDeadline: Duration = .seconds(90), hold: @escaping Hold = CodexAppServerTransport.hookServer(),
         release: @escaping ClaudeCodeTransport.Release = ClaudeCodeTransport.hookServerRelease(),
         keys: @escaping HarnessCredentials.KeyLookup = HarnessCredentials.live) {
        (events, continuation) = AsyncStream.makeStream(of: AgentEvent.self)
        self.cwd = cwd; self.threadId = resume; self.model = model; self.sandbox = sandbox
        self.executable = executable; self.startupDeadline = startupDeadline
        self.hold = hold; self.release = release; self.keys = keys
    }

    func setBilling(_ billing: AgentBilling) -> Bool {
        // Codex takes only OpenAI's key.
        guard billing == .subscription || billing == .apiKey(.codex) else { return false }
        lock.withLock { self.billing = billing }
        return true
    }

    /// The process's arguments and environment for one turn: `app-server`,
    /// for Codex · API its provider (naming the variable, never the key),
    /// and who pays, last on the environment.
    nonisolated static func command(direct: Bool, path: String?, extra: [String: String], billing: AgentBilling,
                                    secret: String?) -> (arguments: [String], environment: [String: String]) {
        var env = extra.merging(LunaMCPHost.noProxy(extra)) { $1 }
        env["PATH"] = path ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        env.merge(HarnessCredentials.overrides(kind: .codex, billing: billing, key: secret)) { $1 }
        return ((direct ? [] : ["app-server"]) + HarnessCredentials.codexArguments(billing), env)
    }

    struct NotFound: LocalizedError {
        var errorDescription: String? { "Codex is not installed. Install it, then try again." }
    }

    /// The server said no. A sign-in problem is said in the user's words.
    struct Refused: LocalizedError {
        let message: String
        var errorDescription: String? {
            message.localizedCaseInsensitiveContains("log") && message.localizedCaseInsensitiveContains("in")
                || message.localizedCaseInsensitiveContains("auth")
                ? "Codex is not signed in. Run codex login in a terminal." : message
        }
    }

    /// Finds `codex`; the first message starts the first run.
    func start() async throws {
        if let executable { lock.withLock { located = (executable, nil, true) }; return }
        let found = await LoginShell.locate(AgentKind.codex.tool, fallbacks: AgentKind.codex.fallbacks)
        guard let url = found.url else { throw NotFound() }
        lock.withLock { located = (url, found.path, false) }
    }

    /// A new turn. A leading `/skill` that names a known skill rides as a skill item.
    func send(_ text: String) async throws {
        try await begin(text)
    }

    func send(_ text: String, images: [URL]) async throws {
        try await begin(text, images: images)
    }

    private func begin(_ text: String, images: [URL] = []) async throws {
        // Luna's tools for this run, on a server that lives as long as it.
        let ticket = lock.withLock { () -> (id: String, token: String)? in
            guard let id = extraEnvironment["LUNA_TASK"], let token = extraEnvironment["LUNA_TASK_TOKEN"],
                  !id.isEmpty, !token.isEmpty else { return nil }
            return (id, token)
        }
        let session: @Sendable () -> String? = { [weak self] in self?.lock.withLock { self?.threadId } ?? nil }
        let role = lock.withLock { LunaMCPHost.Role(environment: extraEnvironment) }
        let host = LunaMCPHost(hasTicket: ticket != nil, role: role, bound: true,
                               call: ClaudeCodeTransport.lunaTools(ticket: ticket, session: session, cwd: cwd.path))
        try await host.start()
        let tools: CodexFrames.Tools = (host.url, host.token)
        // The key for this spawn, read now; a resting key stops the turn before it starts.
        let credential: String?
        do {
            if let provider = lock.withLock({ billing.provider }) { credential = try await keys(provider) } else { credential = nil }
        } catch { host.stop(); throw error }
        let lookup = lock.withLock { secretsLookup }
        let given = await lookup?() ?? [:]
        lock.withLock { sessionSecrets = given }
        let built: (LineProcess, CodexRun.Plan)
        do { built = try plan(text, tools: tools, secret: credential, images: images) } catch { host.stop(); throw error }
        let (process, plan) = built
        try launch(process, plan, host: host)
    }

    private func plan(_ text: String, tools: CodexFrames.Tools, secret: String?, images: [URL] = []) throws -> (LineProcess, CodexRun.Plan) {
        try lock.withLock { () throws -> (LineProcess, CodexRun.Plan) in
            guard let located else { throw NotFound() }
            if let problem = CodexFrames.effortProblem(effort, model: models.first { $0.id == (model ?? "") }) {
                throw Refused(message: problem)
            }
            var body = text
            var skill: AgentCommand?
            if text.hasPrefix("/") {
                let name = text.dropFirst().split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
                if let known = skills.first(where: { $0.name == name }) {
                    skill = known
                    body = text.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces)
                }
            }
            let (cwd, model, mode, effort) = (self.cwd, self.model, sandbox, self.effort)
            let provider = billing == .apiKey(.codex) ? HarnessCredentials.codexProvider : nil
            let thread = threadId.map { CodexFrames.threadResume(threadId: $0, cwd: cwd, model: model, mode: mode, effort: effort, mcpConfig: tools, provider: provider, mcpOff: MCPServers.codexOff(MCPServersOff.read(.codex))) }
                ?? CodexFrames.threadStart(cwd: cwd, model: model, mode: mode, effort: effort, mcpConfig: tools, provider: provider, mcpOff: MCPServers.codexOff(MCPServersOff.read(.codex)))
            var plan = CodexRun.Plan(resume: threadId, thread: thread, turn: { thread in
                // A skill the user installed under that name wins over Codex's own command.
                (skill == nil ? CodexFrames.command(text, threadId: thread) : nil)
                    ?? ("turn/start", CodexFrames.turnStart(threadId: thread, text: body, skill: skill, model: model, effort: effort, mode: mode, cwd: cwd,
                                                            images: images))
            }, catalog: launches == 0)
            plan.name = name
            launches += 1
            let command = Self.command(direct: located.direct, path: located.path, extra: sessionSecrets.merging(extraEnvironment) { $1 }, billing: billing, secret: secret)
            let process = LineProcess(executable: located.url, arguments: command.arguments, cwd: cwd, environment: command.environment)
            return (process, plan)
        }
    }

    /// The user's name for the thread. A run going names it now; with none,
    /// a short run of its own resumes the thread and names it (no turn), so
    /// `codex resume` shows it at once; each later turn names it again if
    /// Codex has another.
    func setName(_ name: String) async {
        let (live, thread) = lock.withLock { () -> (CodexRun?, String?) in
            self.name = name
            return (run.flatMap { $0.isLive ? $0 : nil }, threadId)
        }
        if let live, let thread = live.threadId ?? thread {
            live.request("thread/name/set", ["threadId": thread, "name": name])
            return
        }
        guard thread != nil else { return }
        let credential: String?
        do {
            if let provider = lock.withLock({ billing.provider }) { credential = try await keys(provider) } else { credential = nil }
        } catch { return }
        guard let built = try? namingPlan(secret: credential) else { return }
        try? launch(built.0, built.1, host: nil)
    }

    /// A run that only names the thread: resumed with no tools, no turn.
    private func namingPlan(secret: String?) throws -> (LineProcess, CodexRun.Plan) {
        try lock.withLock { () throws -> (LineProcess, CodexRun.Plan) in
            guard let located else { throw NotFound() }
            guard let threadId else { throw NotFound() }
            let provider = billing == .apiKey(.codex) ? HarnessCredentials.codexProvider : nil
            let thread = CodexFrames.threadResume(threadId: threadId, cwd: cwd, model: model, mode: sandbox, effort: effort, mcpConfig: nil, provider: provider, mcpOff: MCPServers.codexOff(MCPServersOff.read(.codex)))
            var plan = CodexRun.Plan(resume: threadId, thread: thread, turn: { _ in ("", [:]) }, catalog: false)
            plan.name = name
            plan.nameOnly = true
            let command = Self.command(direct: located.direct, path: located.path, extra: sessionSecrets.merging(extraEnvironment) { $1 }, billing: billing, secret: secret)
            return (LineProcess(executable: located.url, arguments: command.arguments, cwd: cwd, environment: command.environment), plan)
        }
    }

    private func launch(_ process: LineProcess, _ plan: CodexRun.Plan, host: LunaMCPHost?) throws {
        let run = CodexRun(process: process, plan: plan, startupDeadline: startupDeadline)
        run.onAsk = { [weak self, weak run] ask in
            guard let self, let run else { return }
            self.ask(ask, on: run)
        }
        run.onWithdrawn = { [weak self] id in self?.withdraw(id) }
        // A naming run never takes the turn's place.
        if !plan.nameOnly { lock.withLock { self.run = run } }
        do { try run.start() } catch { host?.stop(); throw error }
        host?.bind(child: process.pid)
        Task { [weak self] in
            for await event in run.events {
                guard let self else { return }
                switch event {
                case .started(let id): self.lock.withLock { self.threadId = id }
                case .models(let found): self.lock.withLock { self.models = found }
                case .commands(let found): self.lock.withLock { self.skills = found }
                default: break
                }
                self.continuation.yield(event)
            }
            host?.stop()
            self?.lock.withLock { if self?.run === run { self?.run = nil } }
            self?.forget(run)
        }
    }

    /// Holds a request for the user's click; the click goes back to this run.
    private func ask(_ ask: CodexAsk, on run: CodexRun) {
        let reply = HookServer.StreamReply { [weak run] body in
            guard let decision = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] else { return }
            run?.answer(ask.id, decision: decision)
        }
        let session = run.threadId ?? lock.withLock { threadId } ?? "codex"
        let id = ObjectIdentifier(run)
        Task { [weak self, hold, release, cwd] in
            guard let token = await hold(ask, session, cwd.path, reply) else { return }
            // Closed while it was being held: it comes off at once.
            let kept = self?.lock.withLock { () -> Bool in
                guard !(self?.closed ?? true) else { return false }
                self?.holds[ask.id] = (token, id)
                return true
            } ?? false
            if !kept { release(token) }
        }
    }

    private func withdraw(_ id: Int) {
        guard let held = lock.withLock({ holds.removeValue(forKey: id) }) else { return }
        release(held.token)
    }

    private func forget(_ run: CodexRun) {
        let id = ObjectIdentifier(run)
        let tokens = lock.withLock { () -> [UUID] in
            let mine = holds.filter { $0.value.run == id }
            for key in mine.keys { holds[key] = nil }
            return mine.values.map(\.token)
        }
        tokens.forEach(release)
    }

    /// Codex takes the model, the policy and the effort per turn: nothing to restart.
    func setModel(_ model: String?) async throws { lock.withLock { self.model = model } }
    func setMode(_ mode: String) async throws { lock.withLock { self.sandbox = mode } }
    func setEffort(_ effort: String?) async throws { lock.withLock { self.effort = effort } }

    private var live: CodexRun? { lock.withLock { run }.flatMap { $0.isLive ? $0 : nil } }

    func interrupt() async { live?.interrupt() }

    func answer(form id: String, _ answer: McpForm.Answer) async { live?.answer(form: id, answer) }

    func steer(_ text: String, id: UUID) async -> Bool {
        live?.steer(text, id: id) ?? false
    }

    /// The session is closed: its run ends, and whatever it held comes off
    /// the queue now (the run's own end is never heard once it is closed).
    func stop() {
        let (run, first, held) = lock.withLock { () -> (CodexRun?, Bool, [UUID]) in
            defer { closed = true; self.run = nil; holds = [:] }
            return (self.run, !closed, holds.values.map(\.token))
        }
        held.forEach(release)
        run?.stop()
        guard first else { return }
        continuation.yield(.exited(0))
        continuation.finish()
    }
}
