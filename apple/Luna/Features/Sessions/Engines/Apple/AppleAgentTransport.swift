import Foundation

/// A session of Apple's runner: Apple Intelligence on this Mac, the one
/// engine with no CLI (`HarnessFindings.dc.html`). No process, no shell,
/// ever: one model session per turn (`AppleRunModel`), the earlier turns
/// carried as text within the model's context, and five file tools inside
/// the project's folder (`AppleFileTools`). Every write is held on
/// `HookServer`'s one queue (the notch's card, the window's) unless the
/// session's mode allows edits; a denial is what the model reads. Its turns
/// cost nothing and nothing leaves the Mac.
final class AppleAgentTransport: AgentTransport, @unchecked Sendable {
    let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation
    private let cwd: URL
    private let model: AppleRunModel
    private let hold: Hold
    private let release: ClaudeCodeTransport.Release
    private let lock = NSLock()
    private let sessionId: String
    private var mode: String
    /// The conversation so far, oldest first: what the next turn carries.
    private var history: [Line] = []
    private var turn: Task<Void, Never>?
    private var interrupted = false
    private var closed = false
    private var announced = false
    /// Writes waiting on the user, by Luna's own id: the queue's hold (once
    /// it is held) and the tool call waiting on the click.
    private var waiting: [UUID: Waiting] = [:]
    /// The tools of this session: one set, so "Always" lasts the session.
    private var tools: AppleFileTools?

    struct Line: Equatable, Sendable {
        enum Role: Equatable, Sendable { case user, assistant, tool }
        let role: Role
        let text: String
    }

    private struct Waiting {
        var token: UUID?
        let resume: CheckedContinuation<AppleDecision, Never>
    }

    /// Puts a write in front of the user: `HookServer`'s queue, as Claude's
    /// and Codex's requests are. Nil when nothing was held (then it is denied).
    typealias Hold = @Sendable (AppleAsk, _ sessionId: String, _ cwd: String, HookServer.StreamReply) async -> UUID?

    static func hookServer(_ server: HookServer = .shared) -> Hold { { ask, session, cwd, reply in
        await MainActor.run {
            server.processPermissionRequest(reply: .stream(reply), payload: ask.payload(sessionId: session, cwd: cwd))
        }
    } }

    /// What the thread and the ticket name the model.
    nonisolated static let modelName = "Apple on-device"

    init(cwd: URL, resume: String? = nil, mode: String = "default", model: AppleRunModel = FoundationRunModel(),
         hold: @escaping Hold = AppleAgentTransport.hookServer(),
         release: @escaping ClaudeCodeTransport.Release = ClaudeCodeTransport.hookServerRelease()) {
        (events, continuation) = AsyncStream.makeStream(of: AgentEvent.self)
        self.cwd = cwd.standardizedFileURL
        self.sessionId = resume ?? "apple-\(UUID().uuidString.lowercased())"
        self.mode = mode
        self.model = model
        self.hold = hold
        self.release = release
    }

    struct NoFolder: LocalizedError {
        let path: String
        var errorDescription: String? { "The project's folder isn't there: \(path)." }
    }

    /// The folder is checked; nothing starts until the first message.
    func start() async throws {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: cwd.path, isDirectory: &isDir), isDir.boolValue else { throw NoFolder(path: cwd.path) }
        let contextTokens = await model.contextTokens()
        let tools = AppleFileTools(workspace: AppleWorkspace(root: cwd), contextTokens: contextTokens,
                                   policy: { [weak self] in self.map { AppleEditPolicy.of(mode: $0.currentMode) } ?? .readOnly },
                                   ask: { [weak self] ask in await self?.ask(ask) ?? .deny },
                                   report: { [weak self] event in self?.toolEvent(event) })
        let first = lock.withLock { () -> Bool in
            self.tools = tools
            defer { announced = true }
            return !announced
        }
        if first { continuation.yield(.started(sessionId: sessionId)) }
    }

    /// The session's messages, when it wakes from rest: the next turn carries them.
    func carry(_ messages: [AgentMessage]) {
        let lines = messages.filter { $0.waiting == nil }.compactMap { m -> Line? in
            switch m.role {
            case .user: Line(role: .user, text: m.text)
            case .assistant: Line(role: .assistant, text: m.text)
            case .tool: m.tool.map { Line(role: .tool, text: $0.label) }
            case .thought, .marker: nil   // another engine's reasoning, the window's dividers: not the conversation
            }
        }
        lock.withLock { if history.isEmpty { history = lines } }
    }

    var currentMode: String { lock.withLock { mode } }

    // MARK: - A turn

    /// Apple's on-device model takes no image on macOS 26: Vision reads each one on the Mac, and its words go instead.
    func send(_ text: String, images: [URL]) async throws {
        var words = text
        for url in images { words += "\n\n" + (await SessionImages.described(url)) }
        try await send(words)
    }

    func send(_ text: String) async throws {
        // `/compact`, as Claude and Codex take it: the earlier turns become one summary the next turns carry.
        if text.trimmingCharacters(in: .whitespacesAndNewlines) == "/compact" { return try await compact() }
        let (tools, earlier) = try lock.withLock { () throws -> (AppleFileTools, [Line]) in
            guard !closed, let tools else { throw NoFolder(path: cwd.path) }
            guard turn == nil else { throw Busy() }
            interrupted = false
            return (tools, history)
        }
        let contextTokens = await model.contextTokens()
        let request = AppleTurnRequest(instructions: Self.instructions(folder: cwd.lastPathComponent),
                                       prompt: Self.prompt(text, history: earlier, contextTokens: contextTokens))
        // Kept before it can end, so its end clears it.
        lock.withLock {
            turn = Task { [weak self] in
                await self?.run(request, text: text, tools: tools, contextTokens: contextTokens)
            }
        }
    }

    /// The earlier turns summarized by the model, the summary carried in their place.
    private func compact() async throws {
        let (tools, earlier) = try lock.withLock { () throws -> (AppleFileTools, [Line]) in
            guard !closed, let tools else { throw NoFolder(path: cwd.path) }
            guard turn == nil else { throw Busy() }
            return (tools, history)
        }
        let contextTokens = await model.contextTokens()
        let request = AppleTurnRequest(instructions: Self.compactInstructions,
                                       prompt: Self.prompt("Summarize the conversation above.", history: earlier, contextTokens: contextTokens))
        lock.withLock {
            turn = Task { [weak self] in
                guard let self else { return }
                defer { self.lock.withLock { self.turn = nil } }
                let began = Date()
                self.continuation.yield(.compacting)
                var summary = ""
                do { for try await snapshot in self.model.respond(request, tools: tools) { summary = snapshot } }
                catch {
                    self.continuation.yield(.compacted)
                    self.continuation.yield(.failed(error.localizedDescription))
                    return
                }
                let kept = Self.compacted(summary)
                self.lock.withLock { self.history = kept.isEmpty ? self.history : kept }
                self.continuation.yield(.compacted)
                let used = ContextBudget.estimate(kept.map(\.text).joined())
                self.continuation.yield(.usage(usedTokens: min(used, contextTokens), contextWindow: contextTokens))
                self.continuation.yield(.turnEnded(TurnSummary(costUSD: 0, durationMs: Int(Date().timeIntervalSince(began) * 1000), model: Self.modelName)))
            }
        }
    }

    nonisolated static let compactInstructions = """
    You summarize a working session between a user and an assistant on a software project, so the work can go on from the summary alone.
    Keep: what the user asked for, decisions made, files changed and why, what is done, what is left, open questions.
    Leave out greetings and anything already undone. Write at most twelve short Markdown bullets. Never add what the conversation does not say.
    """

    /// The history after a compact: the summary alone, as the assistant's line.
    nonisolated static func compacted(_ summary: String) -> [Line] {
        let s = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? [] : [Line(role: .assistant, text: "Summary of the conversation so far:\n" + s)]
    }

    struct Busy: LocalizedError {
        var errorDescription: String? { "Apple's runner is still on the last message." }
    }

    /// Where a bubble's text starts in the reply's snapshots: a tool's row
    /// in between opens a new bubble.
    private var bubbleStart = 0
    private var shown = ""
    private var afterTool = false

    private func run(_ request: AppleTurnRequest, text: String, tools: AppleFileTools, contextTokens: Int) async {
        let began = Date()
        defer { lock.withLock { turn = nil } }
        lock.withLock { bubbleStart = 0; shown = ""; afterTool = false; writing = []; wrote = 0 }
        continuation.yield(.messageStarted(id: UUID().uuidString))
        var reply = ""
        var failure: Error?
        do {
            for try await snapshot in model.respond(request, tools: tools) {
                if Task.isCancelled { break }
                reply = snapshot
                show(snapshot)
            }
        } catch {
            failure = error
        }
        let (stopped, wasInterrupted) = lock.withLock { (closed, interrupted) }
        guard !stopped else { return }
        var rest = lock.withLock { String(reply.dropFirst(min(bubbleStart, reply.count))) }
        if let note = Self.factCheck(reply: reply, wrote: lock.withLock({ wrote })), failure == nil {
            rest += (rest.isEmpty ? "" : "\n\n") + "_\(note)_"
        }
        if !rest.isEmpty { continuation.yield(.message(rest)) }
        // A checklist in its reply is its plan: the strip over the composer reads it.
        let steps = SessionPlan.fromChecklist(reply)
        if !steps.isEmpty { continuation.yield(.plan(steps)) }
        lock.withLock {
            history.append(Line(role: .user, text: text))
            if !reply.isEmpty { history.append(Line(role: .assistant, text: reply)) }
        }
        let used = ContextBudget.estimate(request.instructions + request.prompt + reply)
        continuation.yield(.usage(usedTokens: min(used, contextTokens), contextWindow: contextTokens))
        if let failure, !wasInterrupted, !(failure is CancellationError) {
            continuation.yield(.failed(failure.localizedDescription))
            return
        }
        continuation.yield(.turnEnded(TurnSummary(costUSD: 0, durationMs: Int(Date().timeIntervalSince(began) * 1000), model: Self.modelName)))
    }

    /// A snapshot as pieces of the bubble being written.
    private func show(_ snapshot: String) {
        let (pieces, opened) = lock.withLock { () -> ([AgentEvent], Bool) in
            var out: [AgentEvent] = []
            var opened = false
            if afterTool { afterTool = false; bubbleStart = shown.count; opened = true }
            if snapshot.hasPrefix(shown) {
                let piece = String(snapshot.dropFirst(shown.count))
                if !piece.isEmpty { out.append(.textDelta(piece)) }
            } else {
                // The model went back on what it wrote: the bubble says the whole of it.
                out.append(.message(String(snapshot.dropFirst(min(bubbleStart, snapshot.count)))))
            }
            shown = snapshot
            return (out, opened)
        }
        if opened { continuation.yield(.messageStarted(id: UUID().uuidString)) }
        pieces.forEach { continuation.yield($0) }
    }

    private func toolEvent(_ event: AgentEvent) {
        guard !lock.withLock({ closed }) else { return }
        lock.withLock {
            afterTool = true
            switch event {
            case .toolStarted(let row) where row.kind == .edit: writing.insert(row.id)
            case .toolFinished(let id, _, false, _) where writing.contains(id): wrote += 1
            default: break
            }
        }
        continuation.yield(event)
    }

    /// This turn's write rows, and how many went through.
    private var writing: Set<String> = []
    private var wrote = 0

    /// Apple's model may say it changed a file it never changed (seen on
    /// device, 2026-11-02: an edit refused for matching three times, then
    /// "I added the function"). A reply that says so with no write gone
    /// through gets Luna's line under it, so the ticket isn't misled.
    nonisolated static func factCheck(reply: String, wrote: Int) -> String? {
        guard wrote == 0 else { return nil }
        let words = Set(reply.lowercased().split { !$0.isLetter }.map(String.init))
        let claims: Set<String> = ["changed", "replaced", "added", "updated", "fixed", "edited", "created", "wrote", "removed", "renamed", "corrected"]
        return words.isDisjoint(with: claims) ? nil : noChangeNote
    }

    nonisolated static let noChangeNote = "Luna: no file was changed in this turn."

    // MARK: - Writes, held on the one queue

    private func ask(_ ask: AppleAsk) async -> AppleDecision {
        let id = UUID()
        return await withCheckedContinuation { (resume: CheckedContinuation<AppleDecision, Never>) in
            let open = lock.withLock { () -> Bool in
                guard !closed, !interrupted else { return false }
                waiting[id] = Waiting(token: nil, resume: resume)
                return true
            }
            guard open else { return resume.resume(returning: .deny) }
            let reply = HookServer.StreamReply { [weak self] body in
                let decision = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] ?? [:]
                self?.settle(id, AppleDecision.from(decision))
            }
            Task { [weak self, hold, release, sessionId, cwd] in
                let token = await hold(ask, sessionId, cwd.path, reply)
                guard let self else { if let token { release(token) }; return }
                guard let token else { return self.settle(id, .deny) }
                let kept = self.lock.withLock { () -> Bool in
                    guard waiting[id] != nil else { return false }
                    waiting[id]?.token = token
                    return true
                }
                // Answered, stopped or interrupted while it was being held: it comes off.
                if !kept { release(token) }
            }
        }
    }

    private func settle(_ id: UUID, _ decision: AppleDecision) {
        guard let w = lock.withLock({ waiting.removeValue(forKey: id) }) else { return }
        w.resume.resume(returning: decision)
    }

    /// Every write waiting is denied and comes off the queue: Stop denies
    /// what waits, and a stream request is never left unanswered.
    private func denyWaiting() {
        let all = lock.withLock { () -> [Waiting] in defer { waiting = [:] }; return Array(waiting.values) }
        for w in all {
            if let token = w.token { release(token) }
            w.resume.resume(returning: .deny)
        }
    }

    // MARK: - Choices

    /// One model on device: nothing to choose.
    func setModel(_ model: String?) async throws {}
    func setMode(_ mode: String) async throws { lock.withLock { self.mode = mode } }
    func setEffort(_ effort: String?) async throws {}

    func interrupt() async {
        let task = lock.withLock { () -> Task<Void, Never>? in interrupted = true; return turn }
        denyWaiting()
        task?.cancel()
    }

    func stop() {
        let (task, first) = lock.withLock { () -> (Task<Void, Never>?, Bool) in
            defer { closed = true; turn = nil }
            return (turn, !closed)
        }
        denyWaiting()
        task?.cancel()
        guard first else { return }
        continuation.yield(.exited(0))
        continuation.finish()
    }

    // MARK: - What the model is told

    nonisolated static func instructions(folder: String) -> String {
        """
        You are Apple Intelligence, working on the software project in the folder "\(folder)" for the user, through Luna.
        You have five tools: listFiles, readFile, searchFiles, editFile and writeFile. Paths are relative to the project's folder.
        You cannot run commands, tests, builds or git, and you cannot reach anything outside the folder.
        Look before you change: search or list, then read the lines you need.
        Make small, exact changes with editFile. Use writeFile only for a new file or a short file you rewrite whole.
        If a change is declined or refused, do not try it again.
        When the work has several steps, start your reply with a short Markdown checklist of them ("- [ ] step"), ticking ("- [x]") what is done.
        When you are done, say in a few sentences what you changed and what is left.
        If the job needs commands, many files or a pull request, say so plainly instead of guessing.
        """
    }

    /// The new message after the earlier turns, newest kept: the earlier
    /// turns take a quarter of the context at most, the message 30 %.
    nonisolated static func prompt(_ text: String, history: [Line], contextTokens: Int) -> String {
        let messageChars = contextTokens * 3 * 3 / 10
        let historyChars = contextTokens * 3 / 4
        var message = text
        if message.count > messageChars {
            message = String(message.prefix(messageChars)) + "\n[The rest of the message is left out: it is too long for Apple's model.]"
        }
        var kept: [String] = []
        var size = 0
        for line in history.reversed() {
            let said = switch line.role {
            case .user: "User: \(line.text)"
            case .assistant: "You: \(line.text)"
            case .tool: "(You used \(line.text))"
            }
            let cut = said.count > 1_200 ? String(said.prefix(1_200)) + " …" : said
            guard size + cut.count <= historyChars else { break }
            size += cut.count
            kept.insert(cut, at: 0)
        }
        guard !kept.isEmpty else { return message }
        return "Earlier in this session:\n" + kept.joined(separator: "\n") + "\n\nNow:\n" + message
    }
}
