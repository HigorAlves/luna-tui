import Foundation
import LunaCore
import LunaRuntime

/// One turn of a Codex session: one `codex app-server` process from
/// `initialize` to `turn/completed`, then ended (PandaCode's per-turn
/// process). The thread is Codex's, kept by id; the next turn is a new run
/// that resumes it. `events` finishes when the run is over.
final class CodexRun: @unchecked Sendable {
    /// What the run asks for once Codex is up: the thread (start or resume),
    /// then the turn on it.
    struct Plan: @unchecked Sendable {
        let resume: String?
        let thread: [String: Any]
        let turn: (_ threadId: String) -> (method: String, params: [String: Any])
        /// The first run of a session also asks for the models and skills.
        let catalog: Bool
        /// The user's name for the thread: set (`thread/name/set`) when Codex has another.
        var name: String? = nil
        /// A run that only names the thread: no turn, ended once Codex answers.
        var nameOnly = false
    }

    let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation
    private let process: LineProcess
    private let plan: Plan
    private let startupDeadline: Duration
    private let lock = NSLock()
    private var stream: CodexStream
    private var nextId = 1
    /// What each request of ours was for, by id.
    private var asked: [Int: String] = [:]
    private var announced = false
    private var phase = 0
    private var done = false, interrupted = false, stopped = false
    /// Forms Codex waits on, by request id.
    private var pendingForms: Set<Int> = []
    /// Our `turn/steer` requests, by id: a refusal hands the message back.
    private var steerRequests: [Int: UUID] = [:]
    /// Requests Codex waits on, by id.
    private var pending: [Int: CodexAsk] = [:]

    /// A request to hold for the user; one Codex withdrew. Set before `start`.
    var onAsk: (@Sendable (CodexAsk) -> Void)?
    var onWithdrawn: (@Sendable (Int) -> Void)?

    init(process: LineProcess, plan: Plan, startupDeadline: Duration = .seconds(90)) {
        (events, continuation) = AsyncStream.makeStream(of: AgentEvent.self)
        self.process = process
        self.plan = plan
        self.startupDeadline = startupDeadline
        stream = CodexStream(threadId: plan.resume)
    }

    var isLive: Bool { lock.withLock { !done && !stopped } }
    var threadId: String? { lock.withLock { stream.threadId } }
    var turnId: String? { lock.withLock { stream.turnId } }

    func start() throws {
        if !process.isRunning { try process.run() }
        request("initialize", CodexFrames.initializeParams)
        Task.detached { [self] in await self.read() }
        Task.detached { [self] in
            try? await Task.sleep(for: startupDeadline)
            if lock.withLock({ phase == 0 && !done && !stopped }) { end(failing: "Codex did not start.") }
        }
    }

    /// A reply to a server request (an approval, an answer).
    func reply(_ line: String) {
        guard isLive else { return }
        process.write(line: line)
    }

    /// A message for the turn under way (`turn/steer`); false when there is
    /// no turn to join. Codex's refusal leaves it for the next turn.
    func steer(_ text: String, id: UUID) -> Bool {
        guard isLive, let thread = threadId, let turn = turnId else { return false }
        lock.withLock { stream.steering(text, id: id) }
        let request = request("turn/steer", CodexFrames.turnSteer(threadId: thread, turnId: turn, text: text))
        lock.withLock { steerRequests[request] = id }
        return true
    }

    /// The user's answer to an MCP server's form, in Codex's words; once.
    func answer(form id: String, _ answer: McpForm.Answer) {
        guard let n = Int(id), lock.withLock({ pendingForms.remove(n) }) != nil else { return }
        reply(McpForm.codexReply(requestId: n, answer))
    }

    /// The user's decision on a held request, in Codex's words; once.
    func answer(_ id: Int, decision: [String: Any]) {
        guard let ask = lock.withLock({ pending.removeValue(forKey: id) }) else { return }
        reply(ask.reply(decision))
    }

    /// Ends the turn: Codex is asked to stop it, then the process goes (it
    /// does not wait for the turn's end, as PandaCode doesn't).
    func interrupt() {
        guard isLive else { return }
        lock.withLock { interrupted = true }
        // What it waits on is declined first, as PandaCode does.
        let waiting = lock.withLock { () -> [CodexAsk] in defer { pending = [:] }; return Array(pending.values) }
        for ask in waiting { process.write(line: ask.reply(["behavior": "deny"])) }
        let forms = lock.withLock { () -> [Int] in defer { pendingForms = [] }; return Array(pendingForms) }
        for id in forms { process.write(line: McpForm.codexReply(requestId: id, .cancel)) }
        if let thread = threadId, let turn = turnId {
            request("turn/interrupt", CodexFrames.turnInterrupt(threadId: thread, turnId: turn))
        }
        Task.detached { [self] in
            try? await Task.sleep(for: .seconds(3))
            process.stop()
        }
    }

    func stop() {
        lock.withLock { stopped = true }
        process.stop()
    }

    @discardableResult
    func request(_ method: String, _ params: [String: Any]) -> Int {
        let id = lock.withLock { () -> Int in
            defer { nextId += 1 }
            asked[nextId] = method
            return nextId
        }
        process.write(line: JSONRPC.request(id: id, method: method, params: params))
        return id
    }

    private func read() async {
        for await line in process.lines {
            guard let incoming = JSONRPC.decode(line) else { continue }
            if case .response(let id, let result, let error) = incoming {
                answered(id, result ?? [:], error)
                continue
            }
            let step = lock.withLock { stopped ? CodexStep() : stream.receive(incoming) }
            // What the turn never took is said before its end, so it is the next turn.
            if step.done { for id in lock.withLock({ stream.undelivered() }) { continuation.yield(.steer(id: id, delivered: false)) } }
            for event in step.events {
                if case .started = event {
                    guard lock.withLock({ () -> Bool in defer { announced = true }; return !announced }) else { continue }
                }
                continuation.yield(event)
            }
            for reply in step.replies { process.write(line: reply) }
            for form in step.forms {
                if let id = Int(form.id) { lock.withLock { _ = pendingForms.insert(id) } }
                continuation.yield(.form(form))
            }
            for id in step.withdrawn where lock.withLock({ pendingForms.remove(id) }) != nil {
                continuation.yield(.formClosed(id: String(id)))
            }
            for ask in step.asks {
                lock.withLock { pending[ask.id] = ask }
                onAsk?(ask)
            }
            for id in step.withdrawn where lock.withLock({ pending.removeValue(forKey: id) }) != nil { onWithdrawn?(id) }
            if step.done { end(failing: nil, said: true) }
        }
        for id in lock.withLock({ stream.undelivered() }) { continuation.yield(.steer(id: id, delivered: false)) }
        let (finished, asked, quiet) = lock.withLock { (done, interrupted, stopped) }
        if !finished && !quiet {
            if asked { continuation.yield(.turnEnded(TurnSummary())) }
            else {
                let why = process.errorText.trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.yield(.failed(why.isEmpty ? "Codex exited before it finished." : why))
            }
        }
        continuation.finish()
    }

    /// One of our requests answered: the handshake moves on.
    private func answered(_ id: Int, _ result: [String: JSONValue], _ error: String?) {
        let method = lock.withLock { asked.removeValue(forKey: id) } ?? ""
        if method == "turn/steer" {
            let message = lock.withLock { steerRequests.removeValue(forKey: id) }
            // Refused (the turn ended, or it was not that turn): it waits for the next.
            if error != nil, let message {
                _ = lock.withLock { stream.undeliveredRemoving(message) }
                continuation.yield(.steer(id: message, delivered: false))
            }
            return
        }
        if let error {
            // The model list and skills are extras; the rest is the turn itself.
            if ["model/list", "skills/list", "turn/interrupt"].contains(method) { return }
            // A name Codex refused is no reason to fail a turn.
            if method == "thread/name/set" { if plan.nameOnly { end(failing: nil, said: true) }; return }
            // `/compact`, `/review`: the turn is theirs; a refusal fails it.
            end(failing: CodexAppServerTransport.Refused(message: error).localizedDescription)
            return
        }
        switch method {
        case "initialize":
            lock.withLock { phase = 1 }
            process.write(line: JSONRPC.notification(method: "initialized"))
            if plan.catalog {
                request("model/list", CodexFrames.modelListParams(cursor: nil))
                request("skills/list", [:])
            }
            request(plan.resume == nil ? "thread/start" : "thread/resume", plan.thread)
        case "thread/start", "thread/resume":
            guard let thread = result["thread"]?["id"]?.string else { return end(failing: "Codex started no thread.") }
            let first = lock.withLock { () -> Bool in
                defer { announced = true }
                return !announced
            }
            if first { continuation.yield(.started(sessionId: thread)) }
            // Codex's name for the thread, and the user's when it differs.
            let known = result["thread"]?["name"]?.string
            if let known { continuation.yield(.named(known)) }
            if let name = plan.name, name != known {
                request("thread/name/set", ["threadId": thread, "name": name])
            } else if plan.nameOnly {
                return end(failing: nil, said: true)
            }
            if plan.nameOnly { return }
            let turn = plan.turn(thread)
            request(turn.method, turn.params)
        case "thread/name/set":
            // Accepted: that is Codex's name for it now (its own `thread/name/updated`
            // may come after a naming run has already ended).
            if let name = plan.name { continuation.yield(.named(name)) }
            if plan.nameOnly { end(failing: nil, said: true) }
        case "turn/start", "review/start", "thread/compact/start":
            if let turn = result["turn"]?["id"]?.string { lock.withLock { stream.began(turn: turn) } }
        case "model/list":
            let page = CodexFrames.models(fromListResult: result)
            if !page.models.isEmpty { continuation.yield(.models(page.models)) }
        case "skills/list":
            let skills = CodexProtocol.commands(fromSkillsResult: result)
            if !skills.isEmpty { continuation.yield(.commands(skills)) }
        default:
            break
        }
    }

    private func end(failing message: String?, said: Bool = false) {
        let first = lock.withLock { () -> Bool in
            defer { done = true }
            return !done && !stopped
        }
        guard first else { return }
        for id in lock.withLock({ stream.undelivered() }) { continuation.yield(.steer(id: id, delivered: false)) }
        if let message { continuation.yield(.failed(message)) }
        else if !said, lock.withLock({ interrupted }) { continuation.yield(.turnEnded(TurnSummary())) }
        process.stop()
    }
}
