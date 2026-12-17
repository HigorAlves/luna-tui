import Foundation

/// What one frame from Claude did: what to show, what to write back, the
/// permission requests to hold for the user and the ones Claude withdrew,
/// and whether the run is over.
struct ClaudeStep: Equatable {
    var events: [AgentEvent] = []
    var writes: [ClaudeWrite] = []
    var permissions: [ClaudePermission] = []
    /// MCP servers' forms to show the user.
    var forms: [McpForm] = []
    var withdrawn: [String] = []
    var done = false
}

/// A `can_use_tool` request: Claude waits on its stdin for the answer.
struct ClaudePermission: Equatable, @unchecked Sendable {
    let requestId: String
    let sessionId: String?
    let tool: String
    let input: [String: Any]
    /// The rules Claude offers to keep, for Always allow.
    let suggestions: [Any]

    /// As a hook's PermissionRequest reads, for `HookServer`'s queue.
    func payload(cwd: String) -> [String: Any] {
        ["session_id": sessionId ?? "unknown", "cwd": cwd, "tool_name": tool, "tool_input": input,
         "permission_suggestions": suggestions]
    }

    static func == (a: Self, b: Self) -> Bool {
        a.requestId == b.requestId && a.tool == b.tool && ModBridge.json(a.input) == ModBridge.json(b.input)
    }
}

/// Claude Code's stream-json, both ways, for one run of `claude -p`: frames
/// in, steps out. Pure: no process, no clock; `ClaudeRun` pipes it. The run
/// opens with `initialize`, the prompt goes once Claude answers it, and the
/// `result` frame ends it. Follows PandaCode's `claude()` parser
/// (providers.rs), verified on 2.1.308 (docs/notch/AGENTS.md).
struct ClaudeProtocol {
    struct Failure: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }

    enum Phase: Equatable { case initializing, running }

    private(set) var phase = Phase.initializing
    private(set) var sessionId: String?
    private var prompt: String?
    /// Images the opening prompt carries (`SessionImages`).
    var images: [URL] = []
    private var text = TextStream()
    /// The main agent's message being written, and the model writing it.
    private var messageId: String?
    private var model: String?
    /// Each message's text blocks so far, for the whole-message snapshot.
    private var written: [String: String] = [:]
    /// Each tool call's input as last shown, and the calls already answered:
    /// Claude repeats a `tool_use` it already sent, even after its result.
    private var toolInputs: [String: String] = [:]
    private var finishedTools: Set<String> = []
    /// A tool's input as it streams, by content block; the block's tool id.
    private var partials: [Int: String] = [:]
    private var blockTools: [Int: (id: String, name: String)] = [:]
    /// A thinking block's text as it streams, by content block; each message's thoughts already said,
    /// so the whole message doesn't say them again.
    private var thinking: [Int: String] = [:]
    private var thoughts: [String: Set<String>] = [:]
    /// Context in use: the message's prompt side, then its output so far.
    private var promptTokens = 0
    private var usedTokens = 0
    private var contextWindow: Int?
    /// The commands `initialize` reported, marked as skills once `init` names them.
    private var catalog: [AgentCommand] = []
    /// Messages sent mid-turn, oldest first, until Claude echoes them; those
    /// sent before `initialize` was answered wait for the prompt.
    private var steers: [(id: UUID, text: String)] = []
    private var heldSteers: [(id: UUID, text: String)] = []
    /// Whether the opening prompt's own echo has come back.
    private var promptEchoed = false
    private var subagents = ClaudeSubagents()
    /// Forms Claude is waiting on, by request id.
    private var pendingForms: Set<String> = []
    /// `can_use_tool` requests Claude is waiting on.
    private var pending: Set<String> = []
    /// Control requests Luna sent, numbered.
    private var nextRequest = 1
    /// Ask what fills the context as the run starts (Labs: Session tools).
    var asksContext = false
    /// `get_context_usage` requests waiting for their answer.
    private var contextAsks: Set<String> = []

    /// The tools of Luna's own MCP server (`LunaMCPHost`, named `luna`).
    static let lunaToolPrefix = "mcp__luna__"
    static let lunaTools = Set(LunaMCPHost.allNames.map { lunaToolPrefix + $0 })

    /// A tool's streamed input is kept up to this many bytes; past it, the
    /// row waits for the whole call (PandaCode's cap).
    static let inputLimit = 4096

    init(prompt: String?, sessionId: String?) {
        self.prompt = prompt
        self.sessionId = sessionId
    }

    /// The frames that open a run: `initialize`, nothing else until it answers.
    func opening() -> ClaudeStep { ClaudeStep(writes: [ClaudeFrames.initialize()]) }

    /// One decoded stdout frame. Throws when it ends the run in failure.
    mutating func receive(_ frame: [String: Any]) throws -> ClaudeStep {
        // A subagent's own frames carry its parent's tool id: its row's, never the thread's.
        if let parent = frame["parent_tool_use_id"] as? String, !parent.isEmpty {
            return ClaudeStep(events: subagents.frame(frame, parent: parent).map { [.subagent($0)] } ?? [])
        }
        switch frame["type"] as? String {
        case "control_response": return try controlResponse(frame)
        case "control_request":  return controlRequest(frame)
        case "control_cancel_request":
            guard let id = frame["request_id"] as? String else { return ClaudeStep() }
            if pendingForms.remove(id) != nil { return ClaudeStep(events: [.formClosed(id: id)]) }
            guard pending.remove(id) != nil else { return ClaudeStep() }
            return ClaudeStep(withdrawn: [id])
        case "system":           return system(frame)
        case "stream_event":     return streamEvent(frame)
        case "assistant":        return assistant(frame)
        case "user":             return user(frame)
        case "rate_limit_event": return rateLimit(frame)
        case "result":           return try result(frame)
        default:                 return ClaudeStep()
        }
    }

    // MARK: - The control channel

    private mutating func controlResponse(_ frame: [String: Any]) throws -> ClaudeStep {
        guard let response = frame["response"] as? [String: Any] else { return ClaudeStep() }
        if let id = response["request_id"] as? String, contextAsks.remove(id) != nil {
            guard response["subtype"] as? String == "success",
                  let c = (response["response"] as? [String: Any]).flatMap(ContextBreakdown.claude) else { return ClaudeStep() }
            return ClaudeStep(events: [.context(c)])
        }
        guard response["request_id"] as? String == ClaudeFrames.initId else { return ClaudeStep() }
        if response["subtype"] as? String == "error" {
            throw Failure(message: response["error"] as? String ?? "Claude Code did not start.")
        }
        let body = response["response"] as? [String: Any] ?? [:]
        catalog = Self.commands(body["commands"])
        var step = ClaudeStep(events: [.catalog(models: Self.models(body["models"]), commands: catalog)])
        phase = .running
        if let prompt {
            step.writes.append(ClaudeFrames.prompt(prompt, sessionId: sessionId, images: images))
            self.prompt = nil
            images = []
        } else {
            promptEchoed = true
        }
        for held in heldSteers {
            step.writes.append(ClaudeFrames.prompt(held.text, sessionId: sessionId))
            steers.append(held)
        }
        heldSteers = []
        return step
    }

    private mutating func controlRequest(_ frame: [String: Any]) -> ClaudeStep {
        guard let id = frame["request_id"] as? String else { return ClaudeStep() }
        let request = frame["request"] as? [String: Any] ?? [:]
        if request["subtype"] as? String == "elicitation", let form = McpForm.claude(requestId: id, request) {
            pendingForms.insert(id)
            return ClaudeStep(forms: [form])
        }
        guard request["subtype"] as? String == "can_use_tool", let tool = request["tool_name"] as? String else {
            return ClaudeStep(writes: [ClaudeFrames.unsupported(requestId: id)])
        }
        // Luna's own tools report and propose (docs/notch/HARNESS.md): no permission card for them
        // (what goes outside waits for the proposal's own click, `ProposalDesk`),
        // as PandaCode passes its own safe tools.
        // Exactly the tools Luna serves: another server named `luna` gets no free pass.
        if Self.lunaTools.contains(tool) {
            return ClaudeStep(writes: [ClaudeFrames.permission(requestId: id, body: [
                "behavior": "allow", "updatedInput": request["input"] as? [String: Any] ?? [:]])])
        }
        pending.insert(id)
        return ClaudeStep(permissions: [ClaudePermission(requestId: id, sessionId: sessionId, tool: tool,
                                                         input: request["input"] as? [String: Any] ?? [:],
                                                         suggestions: request["permission_suggestions"] as? [Any] ?? [])])
    }

    /// The user's answer to request `id` (a hook decision's body); nil when
    /// Claude is no longer waiting on it.
    mutating func answer(_ id: String, body: [String: Any]) -> ClaudeWrite? {
        guard pending.remove(id) != nil else { return nil }
        return ClaudeFrames.permission(requestId: id, body: body)
    }

    /// Every request still waiting, denied, and every form cancelled: the turn is being stopped.
    mutating func denyPending() -> [ClaudeWrite] {
        defer { pending = []; pendingForms = [] }
        return pending.sorted().map {
            ClaudeFrames.permission(requestId: $0, body: ["behavior": "deny", "message": "Stopped in Luna"])
        } + pendingForms.sorted().map { McpForm.claudeReply(requestId: $0, .cancel) }
    }

    /// The user's answer to a form; nil when Claude no longer waits on it.
    mutating func answer(form id: String, _ answer: McpForm.Answer) -> ClaudeWrite? {
        guard pendingForms.remove(id) != nil else { return nil }
        return McpForm.claudeReply(requestId: id, answer)
    }

    // MARK: - What Luna asks

    /// A message for the turn under way: written now, or after the prompt
    /// when Claude has not answered `initialize` yet.
    mutating func steer(_ text: String, id: UUID) -> [ClaudeWrite] {
        guard phase == .running else {
            heldSteers.append((id, text))
            return []
        }
        steers.append((id, text))
        return [ClaudeFrames.prompt(text, sessionId: sessionId)]
    }

    /// Messages Claude never took; each said once.
    mutating func undelivered() -> [UUID] {
        defer { steers = []; heldSteers = [] }
        return (steers + heldSteers).map(\.id)
    }

    /// Ends the turn under way; the session id stays.
    mutating func interrupt() -> ClaudeWrite { ClaudeFrames.interrupt(id: requestId()) }
    mutating func setModel(_ model: String?) -> ClaudeWrite { ClaudeFrames.setModel(model, id: requestId()) }
    mutating func setPermissionMode(_ mode: String) -> ClaudeWrite { ClaudeFrames.setPermissionMode(mode, id: requestId()) }
    mutating func stopTask(_ task: String) -> ClaudeWrite { ClaudeFrames.stopTask(task, id: requestId()) }
    mutating func setEffort(_ effort: String?) -> ClaudeWrite { ClaudeFrames.setEffort(effort, id: requestId()) }
    mutating func contextUsage() -> ClaudeWrite {
        let id = requestId()
        contextAsks.insert(id)
        return ClaudeFrames.contextUsage(id: id)
    }

    private mutating func requestId() -> String {
        defer { nextRequest += 1 }
        return "luna-\(nextRequest)"
    }

    static func models(_ value: Any?) -> [AgentModel] {
        (value as? [[String: Any]] ?? []).compactMap { m in
            guard let id = m["value"] as? String else { return nil }
            return AgentModel(id: id, label: m["displayName"] as? String ?? id,
                              resolvedModel: m["resolvedModel"] as? String,
                              efforts: m["supportedEffortLevels"] as? [String] ?? [],
                              description: (m["description"] as? String).flatMap { $0.isEmpty ? nil : $0 })
        }
    }

    static func commands(_ value: Any?) -> [AgentCommand] {
        (value as? [[String: Any]] ?? []).compactMap { c in
            guard let name = c["name"] as? String else { return nil }
            return AgentCommand(name: name, description: c["description"] as? String ?? "", isSkill: false)
        }
    }

    // MARK: - The conversation

    private mutating func system(_ frame: [String: Any]) -> ClaudeStep {
        switch frame["subtype"] as? String {
        case "init":
            guard let id = frame["session_id"] as? String else { return ClaudeStep() }
            sessionId = id
            var step = ClaudeStep(events: [.started(sessionId: id)])
            if let details = SessionDetails.claude(frame) { step.events.append(.details(details)) }
            if asksContext { step.writes.append(contextUsage()) }
            // `initialize` describes the commands; `init` says which are skills.
            if let skills = (frame["skills"] as? [String]).map(Set.init), !catalog.isEmpty {
                catalog = catalog.map { AgentCommand(name: $0.name, description: $0.description, isSkill: skills.contains($0.name)) }
                step.events.append(.catalog(models: [], commands: catalog))
            }
            return step
        case "status" where frame["status"] as? String == "compacting":
            return ClaudeStep(events: [.compacting])
        case "compact_boundary":
            return ClaudeStep(events: [.compacted])
        case "informational":
            // A `UserPromptSubmit` hook blocked the prompt: the turn ends with nothing said.
            guard let outcome = frame["prompt_submit_outcome"] as? [String: Any],
                  outcome["kind"] as? String == "blocked_by_hook" else { return ClaudeStep() }
            return ClaudeStep(events: [.promptRefused(outcome["reason"] as? String ?? "")])
        case "task_started", "task_progress", "task_notification":
            var events: [AgentEvent] = subagents.task(frame).map { [.subagent($0)] } ?? []
            // A shell or server left running: the Processes tab lists it, Stop sends `stop_task`.
            if let p = SessionProcess.from(claude: frame) {
                if let started = p.process { events.append(.process(started)) }
                if let ended = p.ended { events.append(.processEnded(id: p.id, status: ended)) }
            }
            return ClaudeStep(events: events)
        default:
            return ClaudeStep()
        }
    }

    private func rateLimit(_ frame: [String: Any]) -> ClaudeStep {
        guard let info = frame["rate_limit_info"] as? [String: Any] else { return ClaudeStep() }
        let resets = (info["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        let rejected = info["status"] as? String == "rejected"
        let limit = AgentEvent.planLimit(kind: info["rateLimitType"] as? String, rejected: rejected, resetsAt: resets)
        return ClaudeStep(events: rejected ? [.limited(resetsAt: resets), limit] : [limit])
    }

    private mutating func streamEvent(_ frame: [String: Any]) -> ClaudeStep {
        guard let event = frame["event"] as? [String: Any] else { return ClaudeStep() }
        switch event["type"] as? String {
        case "message_start":
            guard let message = event["message"] as? [String: Any], let id = message["id"] as? String else { return ClaudeStep() }
            messageId = id
            partials = [:]; blockTools = [:]; thinking = [:]
            if let model = message["model"] as? String { self.model = model }
            var step = ClaudeStep(events: [.messageStarted(id: id)])
            if let usage = message["usage"] as? [String: Any] {
                promptTokens = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]
                    .reduce(0) { $0 + (usage[$1] as? Int ?? 0) }
                usedTokens = promptTokens + (usage["output_tokens"] as? Int ?? 0)
                step.events.append(.usage(usedTokens: usedTokens, contextWindow: contextWindow))
            }
            return step
        case "message_delta":
            guard let output = (event["usage"] as? [String: Any])?["output_tokens"] as? Int else { return ClaudeStep() }
            usedTokens = promptTokens + output
            return ClaudeStep(events: [.usage(usedTokens: usedTokens, contextWindow: contextWindow)])
        case "content_block_start":
            guard let index = event["index"] as? Int, let block = event["content_block"] as? [String: Any] else { return ClaudeStep() }
            if block["type"] as? String == "thinking" {
                thinking[index] = block["thinking"] as? String ?? ""
                return ClaudeStep()
            }
            guard block["type"] as? String == "tool_use", let id = block["id"] as? String else { return ClaudeStep() }
            let name = block["name"] as? String ?? "Tool"
            blockTools[index] = (id, name)
            partials[index] = ""
            return ClaudeStep(events: showTool(id: id, name: name, input: [:]))
        case "content_block_delta":
            guard let delta = event["delta"] as? [String: Any] else { return ClaudeStep() }
            switch delta["type"] as? String {
            case "text_delta":
                guard let id = messageId, let piece = delta["text"] as? String else { return ClaudeStep() }
                return ClaudeStep(events: [.textDelta(text.delta(id, piece))])
            case "thinking_delta":
                guard let index = event["index"] as? Int, let piece = delta["thinking"] as? String, thinking[index] != nil else { return ClaudeStep() }
                thinking[index]? += piece
                return ClaudeStep()
            case "input_json_delta":
                guard let index = event["index"] as? Int, let piece = delta["partial_json"] as? String,
                      let sofar = partials[index] else { return ClaudeStep() }
                // Past the cap the input is dropped, not cut: half a JSON says nothing.
                partials[index] = sofar.utf8.count + piece.utf8.count > Self.inputLimit ? nil : sofar + piece
                return ClaudeStep()
            default:
                return ClaudeStep()
            }
        case "content_block_stop":
            guard let index = event["index"] as? Int else { return ClaudeStep() }
            if let thought = thinking.removeValue(forKey: index) { return ClaudeStep(events: think(thought, in: messageId ?? "")) }
            guard let tool = blockTools.removeValue(forKey: index) else { return ClaudeStep() }
            guard let json = partials.removeValue(forKey: index), !json.isEmpty,
                  let input = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else { return ClaudeStep() }
            return ClaudeStep(events: showTool(id: tool.id, name: tool.name, input: input))
        default:
            return ClaudeStep()
        }
    }

    /// A thought, once per message: the streamed block and the whole message carry the same one.
    private mutating func think(_ thought: String, in message: String) -> [AgentEvent] {
        let text = thought.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, thoughts[message, default: []].insert(text).inserted else { return [] }
        return [.thinking(text)]
    }

    /// A tool call's row: started the first time, updated when its input
    /// changes, left alone once answered.
    private mutating func showTool(id: String, name: String, input: [String: Any]) -> [AgentEvent] {
        guard !finishedTools.contains(id) else { return [] }
        let key = ModBridge.json(input)
        let row = ClaudeStream.record(id: id, tool: name, input: input)
        // A TodoWrite is the plan as it stands: the strip over the composer reads it.
        let plan: [AgentEvent] = name == "TodoWrite" ? [.plan(SessionPlan.fromTodos(input["todos"] as? [[String: Any]] ?? []))] : []
        guard let shown = toolInputs[id] else {
            toolInputs[id] = key
            return [.toolStarted(row)] + plan
        }
        guard shown != key, !input.isEmpty else { return [] }
        toolInputs[id] = key
        return [.toolUpdated(row)] + plan
    }

    private mutating func assistant(_ frame: [String: Any]) -> ClaudeStep {
        guard let message = frame["message"] as? [String: Any] else { return ClaudeStep() }
        let id = message["id"] as? String ?? messageId ?? ""
        var step = ClaudeStep()
        for block in message["content"] as? [[String: Any]] ?? [] {
            switch block["type"] as? String {
            case "text":
                written[id, default: ""] += block["text"] as? String ?? ""
                if let tail = text.snapshot(id, written[id] ?? ""), !tail.isEmpty { step.events.append(.textDelta(tail)) }
            case "thinking":
                step.events += think(block["thinking"] as? String ?? "", in: id)
            case "tool_use":
                guard let toolId = block["id"] as? String else { continue }
                let name = block["name"] as? String ?? "Tool", input = block["input"] as? [String: Any] ?? [:]
                step.events += showTool(id: toolId, name: name, input: input)
                if subagents.isAgent(name), let row = subagents.called(id: toolId, input: input) { step.events.append(.subagent(row)) }
            default:
                continue
            }
        }
        return step
    }

    private mutating func user(_ frame: [String: Any]) -> ClaudeStep {
        if frame["isReplay"] as? Bool == true { return echoed(frame) }
        let content = (frame["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
        return ClaudeStep(events: content.compactMap { block in
            guard block["type"] as? String == "tool_result", let id = block["tool_use_id"] as? String else { return nil }
            finishedTools.insert(id)
            let output = Self.output(block["content"]), isError = block["is_error"] as? Bool ?? false
            return .toolFinished(id: id, output: output, isError: isError,
                                 exitCode: isError ? ToolRecord.exitCode(inOutput: output) : nil)
        })
    }

    /// Claude took a message: the first echo is the prompt's own, a later
    /// one the steer with its text, else the oldest (PandaCode's rule).
    private mutating func echoed(_ frame: [String: Any]) -> ClaudeStep {
        guard promptEchoed else { promptEchoed = true; return ClaudeStep() }
        guard !steers.isEmpty else { return ClaudeStep() }
        let text = Self.output((frame["message"] as? [String: Any])?["content"])
        let index = steers.firstIndex { $0.text == text } ?? 0
        return ClaudeStep(events: [.steer(id: steers.remove(at: index).id, delivered: true)])
    }

    private static func output(_ content: Any?) -> String {
        if let text = content as? String { return text }
        return (content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    private mutating func result(_ frame: [String: Any]) throws -> ClaudeStep {
        let subtype = frame["subtype"] as? String ?? ""
        if frame["is_error"] as? Bool == true || subtype.hasPrefix("error") {
            let errors = frame["errors"] as? [String] ?? []
            throw Failure(message: errors.first ?? frame["result"] as? String ?? (subtype.isEmpty ? "The turn failed." : subtype))
        }
        if let id = frame["session_id"] as? String { sessionId = id }
        // A message still unechoed is Claude's next turn, in this process.
        guard steers.isEmpty else { return ClaudeStep() }
        // A background agent still at work: the user's turn ended, the process
        // stays, and Claude takes a turn of its own when the agent finishes.
        var step = ClaudeStep(done: subagents.running.isEmpty)
        // The reply whole, once more: a tail the pieces lost still reaches the thread.
        if let id = messageId, let whole = frame["result"] as? String,
           let tail = text.snapshot(id, whole), !tail.isEmpty {
            step.events.append(.textDelta(tail))
        }
        if let model, let window = ((frame["modelUsage"] as? [String: Any])?[model] as? [String: Any])?["contextWindow"] as? Int {
            contextWindow = window
            step.events.append(.usage(usedTokens: usedTokens, contextWindow: window))
        }
        step.events.append(.turnEnded(TurnSummary(costUSD: frame["total_cost_usd"] as? Double,
                                                  durationMs: frame["duration_ms"] as? Int, model: model)))
        return step
    }
}
