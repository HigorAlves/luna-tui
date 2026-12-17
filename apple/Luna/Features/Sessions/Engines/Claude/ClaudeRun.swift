import Foundation
import LunaRuntime

/// One turn of a Claude Code session: one `claude -p` process from
/// `initialize` to its `result`, then ended (PandaCode's per-turn process).
/// The conversation is Claude Code's, kept by session id; the next turn is a
/// new run with `--resume`. `events` finishes when the run is over.
final class ClaudeRun: @unchecked Sendable {
    struct Launch: Sendable {
        let executable: URL
        let arguments: [String]
        let cwd: URL
        let environment: [String: String]
    }

    struct DidNotStart: LocalizedError {
        var errorDescription: String? { "Claude Code did not start." }
    }

    let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation
    private let process: LineProcess
    private let startupDeadline: Duration
    private let lock = NSLock()
    private var proto: ClaudeProtocol
    private var done = false
    private var interrupted = false
    private var stopped = false

    /// A permission request to hold for the user; one Claude withdrew. Set before `start`.
    var onPermission: (@Sendable (ClaudePermission) -> Void)?
    var onWithdrawn: (@Sendable (String) -> Void)?

    /// The user's answer to an MCP server's form.
    func answer(form id: String, _ answer: McpForm.Answer) {
        guard isLive, let frame = lock.withLock({ proto.answer(form: id, answer) }) else { return }
        write([frame])
    }

    /// Ask what fills the context as it starts (`ClaudeProtocol.asksContext`).
    var asksContext: Bool {
        get { lock.withLock { proto.asksContext } }
        set { lock.withLock { proto.asksContext = newValue } }
    }

    convenience init(_ launch: Launch, prompt: String?, sessionId: String?, images: [URL] = [], startupDeadline: Duration = .seconds(90)) {
        self.init(process: LineProcess(executable: launch.executable, arguments: launch.arguments,
                                       cwd: launch.cwd, environment: launch.environment),
                  prompt: prompt, sessionId: sessionId, images: images, startupDeadline: startupDeadline)
    }

    /// A run on a process already started: a warm spare (`ClaudeWarmPool`).
    init(process: LineProcess, prompt: String?, sessionId: String?, images: [URL] = [], startupDeadline: Duration = .seconds(90)) {
        (events, continuation) = AsyncStream.makeStream(of: AgentEvent.self)
        self.process = process
        proto = ClaudeProtocol(prompt: prompt, sessionId: sessionId)
        proto.images = images
        self.startupDeadline = startupDeadline
    }

    /// Whether the user stopped it: then its end is not one to start a spare after.
    var wasInterrupted: Bool { lock.withLock { interrupted } }

    /// Its process.
    var pid: pid_t { process.pid }

    /// Whether the process is still Claude's to talk to.
    var isLive: Bool { lock.withLock { !done && !stopped } }

    func start() throws {
        if !process.isRunning { try process.run() }
        write(lock.withLock { proto.opening().writes })
        Task.detached { [self] in await self.read() }
        Task.detached { [self] in
            try? await Task.sleep(for: startupDeadline)
            let late = lock.withLock { proto.phase == .initializing && !done && !stopped }
            if late { end(failing: DidNotStart().errorDescription) }
        }
    }

    /// A control request or message for Claude, made by the protocol so its
    /// request ids and session stay its own.
    func send(_ make: (inout ClaudeProtocol) -> ClaudeWrite) {
        guard isLive else { return }
        write([lock.withLock { make(&proto) }])
    }

    /// A message for the turn under way; false once the run is over.
    func steer(_ text: String, id: UUID) -> Bool {
        guard isLive else { return false }
        write(lock.withLock { proto.steer(text, id: id) })
        return true
    }

    /// The user's answer to a held request.
    func answer(_ requestId: String, body: [String: Any]) {
        guard isLive, let frame = lock.withLock({ proto.answer(requestId, body: body) }) else { return }
        write([frame])
    }

    /// Ends the turn: what Claude waits on is denied, Claude is asked to
    /// stop, then the process goes (it does not wait for a `result`, as
    /// PandaCode doesn't).
    func interrupt() {
        guard isLive else { return }
        lock.withLock { interrupted = true }
        write(lock.withLock { proto.denyPending() })
        send { $0.interrupt() }
        Task.detached { [self] in
            try? await Task.sleep(for: .seconds(3))
            process.stop()
        }
    }

    /// Ends the process now; nothing more is said.
    func stop() {
        lock.withLock { stopped = true }
        process.stop()
    }

    private func write(_ frames: [ClaudeWrite]) {
        for frame in frames { process.write(line: frame.line) }
    }

    private func read() async {
        for await line in process.lines {
            // A line that is not JSON says nothing: skipped, not fatal.
            guard let frame = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
            let step: ClaudeStep
            do {
                step = try lock.withLock { () throws -> ClaudeStep in
                    guard !stopped else { return ClaudeStep() }
                    return try proto.receive(frame)
                }
            } catch {
                end(failing: lock.withLock { interrupted } ? nil : error.localizedDescription)
                continue
            }
            // A run already ended (a failure, a stop) has nothing more to say to Claude.
            if isLive { write(step.writes) }
            for event in step.events { continuation.yield(event) }
            for ask in step.permissions { onPermission?(ask) }
            for form in step.forms { continuation.yield(.form(form)) }
            for id in step.withdrawn { onWithdrawn?(id) }
            if step.done { end(failing: nil, said: true) }
        }
        // The process is gone: what it never took waits for the next turn.
        for id in lock.withLock({ proto.undelivered() }) { continuation.yield(.steer(id: id, delivered: false)) }
        // A turn it never finished is a failure, unless asked.
        let (finished, asked, quiet) = lock.withLock { (done, interrupted, stopped) }
        if !finished && !quiet {
            if asked {
                continuation.yield(.turnEnded(TurnSummary()))
            } else {
                let why = process.errorText.trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.yield(.failed(why.isEmpty ? "Claude Code exited before it finished." : why))
            }
        }
        continuation.finish()
    }

    /// The run is over: said once, then the process is ended. `said` when
    /// the turn's own end already reached the session.
    private func end(failing message: String?, said: Bool = false) {
        let first = lock.withLock { () -> Bool in
            defer { done = true }
            return !done && !stopped
        }
        guard first else { return }
        // What the turn never took is said before its end, so it is the next turn.
        for id in lock.withLock({ proto.undelivered() }) { continuation.yield(.steer(id: id, delivered: false)) }
        if let message { continuation.yield(.failed(message)) }
        else if !said, lock.withLock({ interrupted }) { continuation.yield(.turnEnded(TurnSummary())) }
        process.stop()
    }
}
