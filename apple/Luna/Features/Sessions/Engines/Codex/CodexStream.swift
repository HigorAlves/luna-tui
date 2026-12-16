import Foundation
import LunaCore

/// What one message from Codex did: what to show, the replies to write
/// back, the server requests it withdrew, and whether the turn is over.
struct CodexStep: Equatable {
    var events: [AgentEvent] = []
    var replies: [String] = []
    /// Requests to hold for the user (`HookServer`'s queue).
    var asks: [CodexAsk] = []
    /// MCP servers' forms to show the user.
    var forms: [McpForm] = []
    var withdrawn: [Int] = []
    var done = false
}

/// A server request Codex waits on: an approval, a permission, a question.
/// Held in `HookServer`'s queue like Claude's; the click's decision (a
/// hook's `{"behavior": …}`) is written back in Codex's words.
struct CodexAsk: Equatable, @unchecked Sendable {
    enum Kind: Equatable, Sendable { case command, fileChange, permissions, question }
    let id: Int
    let kind: Kind
    let params: [String: JSONValue]

    /// As a hook's PermissionRequest reads, for the queue. `agent` keeps it
    /// off the notch's sessions, which are Claude Code's.
    func payload(sessionId: String, cwd: String) -> [String: Any] {
        var p: [String: Any] = ["session_id": sessionId, "cwd": cwd, "agent": "codex"]
        // The model's own word for why, under the command in the Inbox's card.
        if kind == .command || kind == .fileChange, let why = params["reason"]?.string, !why.isEmpty { p["reason"] = why }
        switch kind {
        case .command:
            p["tool_name"] = "Bash"
            var input: [String: Any] = ["command": CodexStream.shellCommand(params["command"]?.string ?? params["reason"]?.string ?? "")]
            // Where it runs, when Codex says: autopilot judges the folder as well as the words.
            if let dir = params["cwd"]?.string, !dir.isEmpty { input["cwd"] = dir }
            p["tool_input"] = input
        case .fileChange:
            p["tool_name"] = "Edit"
            p["tool_input"] = ["file_path": params["grantRoot"]?.string ?? params["reason"]?.string ?? ""]
        case .permissions:
            // What is granted, beside the model's own reason for it.
            let granted = params["permissions"].map { JSONRPC.line(["permissions": Self.any($0)]) } ?? "{}"
            p["tool_name"] = "Permissions"
            p["tool_input"] = ["command": "\(params["reason"]?.string ?? "More access") · asks for \(granted)"]
        case .question:
            p["tool_name"] = "AskUserQuestion"
            p["tool_input"] = ["questions": (params["questions"]?.array ?? []).map { q in
                ["question": q["question"]?.string ?? "", "header": q["header"]?.string ?? "Question", "multiSelect": false,
                 "options": (q["options"]?.array ?? []).map { o in
                     // The detail and the default ride along for the window's card (Labs: Session tools).
                     var option: [String: Any] = ["label": o["label"]?.string ?? ""]
                     if let d = o["description"]?.string { option["description"] = d }
                     if ["default", "isDefault", "recommended"].contains(where: { o[$0]?.bool == true }) { option["isDefault"] = true }
                     return option
                 }] as [String: Any]
            }]
        }
        return p
    }

    /// The JSON-RPC reply for a decision, in the shape each request takes.
    func reply(_ decision: [String: Any]) -> String {
        let allowed = decision["behavior"] as? String == "allow"
        switch kind {
        case .command, .fileChange:
            let word = !allowed ? "decline" : decision["updatedPermissions"] != nil ? "acceptForSession" : "accept"
            return JSONRPC.reply(id: id, result: ["decision": word])
        case .permissions:
            let asked = (params["permissions"]).map(Self.any) ?? [:]
            return JSONRPC.reply(id: id, result: allowed ? ["permissions": asked, "scope": "turn"] : ["permissions": [:] as [String: Any]])
        case .question:
            guard allowed else { return JSONRPC.reply(id: id, result: ["answers": [:] as [String: Any]]) }
            let given = (decision["updatedInput"] as? [String: Any])?["answers"] as? [String: Any] ?? [:]
            var answers: [String: Any] = [:]
            for q in params["questions"]?.array ?? [] {
                guard let qid = q["id"]?.string, let text = q["question"]?.string, let answer = given[text] as? String else { continue }
                answers[qid] = ["answers": [answer]]
            }
            return JSONRPC.reply(id: id, result: ["answers": answers])
        }
    }

    private static func any(_ value: JSONValue) -> Any {
        switch value {
        case .null: NSNull()
        case .bool(let b): b
        case .number(let n): n
        case .string(let s): s
        case .array(let a): a.map(any)
        case .object(let o): o.mapValues(any)
        }
    }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.kind == b.kind }
}

/// Codex's `app-server` stream for one thread, PandaCode's way
/// (`providers.rs` 1752-1936): another thread's or turn's frames are
/// dropped, a message's whole text says only what its pieces missed, every
/// item is a row, and the context is the last request's. Pure; verified on
/// 0.164.0 (docs/notch/AGENTS.md).
struct CodexStream {
    private(set) var threadId: String?
    private(set) var turnId: String?
    /// Every id the turn goes by: a review's `turn/started` names one turn
    /// while its items and its end carry the id `review/start` answered with
    /// (0.164.0, 2026-10-30).
    private var turns: Set<String> = []
    private var text = TextStream()
    /// Messages sent into the turn, until Codex echoes them as a `userMessage`.
    private var steers: [(id: UUID, text: String)] = []
    private var promptEchoed = false
    /// Subagents: each row by its spawning call's id, and the child threads behind them.
    private var agents: [String: SubagentSnapshot] = [:]
    private var children: [String: String] = [:]
    /// The last rate-limit windows Codex reported, for when a limit is hit.
    private var rateLimits: JSONValue?
    /// The thread's token totals before this turn's first request, and as
    /// last reported: what the turn used is the difference (`TurnSummary.tokens`).
    private var usageBase: CodexUsage?
    private var usageNow: CodexUsage?

    init(threadId: String?) { self.threadId = threadId }

    /// Our own request started the turn: its answer's id is the turn's.
    mutating func began(turn id: String) {
        turns.insert(id)
        turnId = id
    }

    /// A message sent into the turn (`turn/steer`), waiting for its echo.
    mutating func steering(_ text: String, id: UUID) { steers.append((id, text)) }

    /// Codex refused this one: it is no longer waited on.
    mutating func undeliveredRemoving(_ id: UUID) -> Bool {
        guard let i = steers.firstIndex(where: { $0.id == id }) else { return false }
        steers.remove(at: i)
        return true
    }

    /// Messages Codex never took; each said once.
    mutating func undelivered() -> [UUID] {
        defer { steers = [] }
        return steers.map(\.id)
    }

    mutating func receive(_ incoming: JSONRPC.Incoming) -> CodexStep {
        switch incoming {
        case .response:
            return CodexStep()
        case .request(let id, let method, let p):
            return request(id: id, method: method, p)
        case .notification(let method, let p):
            // A subagent's own thread fills its row, never this thread.
            if let thread = p["threadId"]?.string, let row = children[thread] { return child(row, method, p) }
            if let thread = p["threadId"]?.string, let mine = threadId, thread != mine { return CodexStep() }
            if let turn = p["turnId"]?.string, !turns.isEmpty, !turns.contains(turn) { return CodexStep() }
            return notification(method, p)
        }
    }

    // MARK: - Notifications

    private mutating func notification(_ method: String, _ p: [String: JSONValue]) -> CodexStep {
        switch method {
        case "thread/started":
            // A subagent's thread names its parent: its row learns its name.
            if let spawn = p["thread"]?["source"]?["subAgent"]?["thread_spawn"] {
                guard let child = p["thread"]?["id"]?.string, let row = children[child], var snapshot = agents[row] else { return CodexStep() }
                if let nick = spawn["agent_nickname"]?.string { snapshot.name = nick }
                agents[row] = snapshot
                return CodexStep(events: [.subagent(snapshot)])
            }
            guard p["thread"]?["source"]?["subAgent"] == nil, let id = p["thread"]?["id"]?.string else { return CodexStep() }
            if threadId == nil { threadId = id }
            guard id == threadId else { return CodexStep() }
            return CodexStep(events: [.started(sessionId: id)])
        case "turn/started":
            if let id = p["turn"]?["id"]?.string { turns.insert(id); if turnId == nil { turnId = id } }
            return CodexStep()
        case "turn/plan/updated":
            // Codex's plan as it stands (v2: `plan: [{step, status}]`): the strip over the composer.
            guard p["threadId"]?.string == nil || p["threadId"]?.string == threadId else { return CodexStep() }
            return CodexStep(events: [.plan(SessionPlan.fromCodex(p["plan"]))])
        case "item/agentMessage/delta":
            guard let id = p["itemId"]?.string, let piece = p["delta"]?.string else { return CodexStep() }
            return CodexStep(events: [.textDelta(text.delta(id, piece))])
        case "item/started":
            guard let item = p["item"] else { return CodexStep() }
            return started(item)
        case "item/completed":
            guard let item = p["item"] else { return CodexStep() }
            return completed(item)
        case "thread/tokenUsage/updated":
            if let total = CodexUsage(p["tokenUsage"]?["total"]), let last = CodexUsage(p["tokenUsage"]?["last"]) {
                if usageBase == nil { usageBase = total - last }
                usageNow = total
            }
            guard let used = p["tokenUsage"]?["last"]?["totalTokens"]?.int else { return CodexStep() }
            return CodexStep(events: [.usage(usedTokens: used, contextWindow: p["tokenUsage"]?["modelContextWindow"]?.int)])
        case "account/rateLimits/updated":
            rateLimits = p["rateLimits"]
            let windows = Self.windows(p["rateLimits"])
            return windows.isEmpty ? CodexStep() : CodexStep(events: [.accountLimits(windows)])
        case "error":
            if p["willRetry"]?.bool == true { return CodexStep() }
            let error = p["error"]
            var step = CodexStep()
            if error?["codexErrorInfo"]?.string == "usageLimitExceeded" { step.events.append(.limited(resetsAt: limitLifts())) }
            step.events.append(.failed(error?["message"]?.string ?? "Codex failed."))
            return step
        case "serverRequest/resolved":
            return CodexStep(withdrawn: p["requestId"]?.int.map { [$0] } ?? [])
        case "turn/completed":
            let turn = p["turn"]
            turnId = nil
            turns = []
            let used = usageNow.map { ($0 - (usageBase ?? CodexUsage())).counts }
            usageBase = nil; usageNow = nil
            if turn?["status"]?.string == "failed" {
                return CodexStep(events: [.failed(turn?["error"]?["message"]?.string ?? "The turn failed.")], done: true)
            }
            return CodexStep(events: [.turnEnded(TurnSummary(durationMs: turn?["durationMs"]?.int, tokens: used))], done: true)
        default:
            return CodexStep()
        }
    }

    /// Codex's windows in the names Claude's use: `primary` is the 5-hour,
    /// `secondary` the week, each by its length when Codex says it.
    nonisolated static func windows(_ limits: JSONValue?) -> [RateLimitWindow] {
        ["primary", "secondary"].compactMap { key -> RateLimitWindow? in
            guard let w = limits?[key], let used = w["usedPercent"]?.double else { return nil }
            let minutes = w["windowDurationMins"]?.int
            let kind = switch minutes {
            case 300?: "five_hour"
            case 10080?: "seven_day"
            case let m?: "\(m)_minutes"
            case nil: key == "primary" ? "five_hour" : "seven_day"
            }
            let resets = w["resetsAt"]?.double.map { Date(timeIntervalSince1970: $0) }
            return RateLimitWindow(kind: kind, percentUsed: Int(used.rounded()), resetsAt: resets)
        }
    }

    /// When a hit limit lifts: the latest reset among the full windows.
    private func limitLifts() -> Date? {
        let full = ["primary", "secondary"].compactMap { rateLimits?[$0] }.filter { ($0["usedPercent"]?.double ?? 0) >= 100 }
        return full.compactMap { $0["resetsAt"]?.double }.max().map { Date(timeIntervalSince1970: $0) }
    }

    // MARK: - Items

    private mutating func started(_ item: JSONValue) -> CodexStep {
        let id = item["id"]?.string ?? ""
        switch item["type"]?.string {
        case "agentMessage": return CodexStep(events: [.messageStarted(id: id)])
        case "userMessage":
            // The first is the prompt's own; a later one, a steer taken (PandaCode's rule).
            guard promptEchoed else { promptEchoed = true; return CodexStep() }
            guard !steers.isEmpty else { return CodexStep() }
            let text = (item["content"]?.array ?? []).compactMap { $0["text"]?.string }.joined(separator: "\n")
            let index = steers.firstIndex { $0.text == text } ?? 0
            return CodexStep(events: [.steer(id: steers.remove(at: index).id, delivered: true)])
        case "commandExecution": return CodexStep(events: [.toolStarted(Self.command(item))])
        case "fileChange": return CodexStep(events: [.toolStarted(Self.fileChange(item))])
        case "mcpToolCall":
            let label = [item["server"]?.string, item["tool"]?.string].compactMap { $0 }.joined(separator: " · ")
            // Luna's own plan is one of the session's Docs.
            let plan = item["server"]?.string == "luna" && item["tool"]?.string == "plan_write" ? item["arguments"]?["markdown"]?.string : nil
            return CodexStep(events: [.toolStarted(ToolRecord(id: id, kind: .other, label: plan == nil ? label : "Plan", detail: "", write: plan.map(DocWrite.plan)))])
        case "dynamicToolCall":
            return CodexStep(events: [.toolStarted(ToolRecord(id: id, kind: .other, label: item["tool"]?.string ?? "Tool", detail: ""))])
        case "webSearch":
            let query = item["query"]?.string ?? ""
            return CodexStep(events: [.toolStarted(ToolRecord(id: id, kind: .other, label: "Web search · \(query.prefix(60))", detail: query))])
        case "contextCompaction": return CodexStep(events: [.compacting])
        case "collabAgentToolCall": return collab(item)
        case "subAgentActivity": return activity(item)
        default: return CodexStep()
        }
    }

    // MARK: - Subagents

    /// A `collabAgentToolCall`: `spawnAgent` makes a row under its call;
    /// `agentsStates` says how each child goes.
    private mutating func collab(_ item: JSONValue) -> CodexStep {
        let id = item["id"]?.string ?? ""
        var step = CodexStep()
        if item["tool"]?.string == "spawnAgent", agents[id] == nil {
            let prompt = item["prompt"]?.string ?? ""
            let name = prompt.isEmpty ? "Agent" : String(prompt.prefix(60))
            agents[id] = SubagentSnapshot(id: id, name: name)
            step.events.append(.toolStarted(ToolRecord(id: id, kind: .other, label: "Agent · \(name)", detail: prompt)))
            step.events.append(.subagent(agents[id]!))
        }
        for thread in (item["receiverThreadIds"]?.array ?? []).compactMap(\.string) where agents[id] != nil {
            children[thread] = id
        }
        if case .object(let states)? = item["agentsStates"] {
            for (thread, state) in states {
                guard let row = children[thread], var snapshot = agents[row] else { continue }
                switch state["status"]?.string {
                case "completed": snapshot.status = .done
                case "errored", "interrupted", "shutdown", "notFound": snapshot.status = .failed
                default: snapshot.status = .running
                }
                if let message = state["message"]?.string, !message.isEmpty { snapshot.lastText = message }
                agents[row] = snapshot
                step.events.append(.subagent(snapshot))
            }
        }
        return step
    }

    /// A `subAgentActivity` (how 0.164.0 reports a subagent): `started` makes
    /// a row under its call id, a later kind for the same child thread ends it.
    private mutating func activity(_ item: JSONValue) -> CodexStep {
        guard let thread = item["agentThreadId"]?.string else { return CodexStep() }
        let kind = item["kind"]?.string ?? ""
        if let row = children[thread], var snapshot = agents[row] {
            // `interacted`: the parent spoke to it; it still works.
            guard kind == "completed" || kind == "interrupted" else { return CodexStep() }
            snapshot.status = kind == "completed" ? .done : .failed
            agents[row] = snapshot
            return CodexStep(events: [.subagent(snapshot), .toolFinished(id: row, output: "", isError: snapshot.status == .failed)])
        }
        guard kind == "started", let id = item["id"]?.string else { return CodexStep() }
        let name = (item["agentPath"]?.string).flatMap { $0.split(separator: "/").last.map(String.init) } ?? "Agent"
        agents[id] = SubagentSnapshot(id: id, name: name)
        children[thread] = id
        return CodexStep(events: [.toolStarted(ToolRecord(id: id, kind: .other, label: "Agent · \(name)", detail: item["agentPath"]?.string ?? "")),
                                  .subagent(agents[id]!)])
    }

    /// A child thread's own notification, as its row.
    private mutating func child(_ row: String, _ method: String, _ p: [String: JSONValue]) -> CodexStep {
        guard var snapshot = agents[row] else { return CodexStep() }
        switch method {
        case "item/started":
            guard let type = p["item"]?["type"]?.string, !["agentMessage", "userMessage", "reasoning"].contains(type) else { return CodexStep() }
            snapshot.tools += 1
            snapshot.lastTool = type == "commandExecution" ? Self.shellCommand(p["item"]?["command"]?.string ?? "") : type
            snapshot.add(.tool, snapshot.lastTool)
        case "item/completed":
            guard p["item"]?["type"]?.string == "agentMessage", let text = p["item"]?["text"]?.string else { return CodexStep() }
            snapshot.lastText = String(text.prefix(32 << 10))
            snapshot.add(.text, snapshot.lastText)
        case "turn/completed":
            snapshot.status = p["turn"]?["status"]?.string == "failed" ? .failed : .done
        default:
            return CodexStep()
        }
        agents[row] = snapshot
        return CodexStep(events: [.subagent(snapshot)])
    }

    private mutating func completed(_ item: JSONValue) -> CodexStep {
        let id = item["id"]?.string ?? ""
        let failed = ["failed", "declined"].contains(item["status"]?.string ?? "")
            || (item["exitCode"]?.int ?? 0) != 0 || item["success"]?.bool == false || item["error"]?["message"] != nil
        switch item["type"]?.string {
        case "agentMessage":
            guard let tail = text.snapshot(id, item["text"]?.string ?? ""), !tail.isEmpty else { return CodexStep() }
            return CodexStep(events: [.textDelta(tail)])
        case "commandExecution":
            return CodexStep(events: [.toolFinished(id: id, output: item["aggregatedOutput"]?.string ?? "", isError: failed,
                                                    exitCode: item["exitCode"]?.int)])
        case "fileChange":
            // The diff is whole only now: the row is drawn again with it.
            return CodexStep(events: [.toolUpdated(Self.fileChange(item)), .toolFinished(id: id, output: "", isError: failed)])
        case "mcpToolCall", "dynamicToolCall":
            let content = item["result"]?["content"]?.array ?? item["contentItems"]?.array ?? []
            let out = item["error"]?["message"]?.string ?? content.compactMap { $0["text"]?.string }.joined(separator: "\n")
            return CodexStep(events: [.toolFinished(id: id, output: out, isError: failed)])
        case "webSearch":
            return CodexStep(events: [.toolFinished(id: id, output: "", isError: failed)])
        case "contextCompaction":
            return CodexStep(events: [.compacted])
        case "reasoning":
            // Its summary as Codex writes it for people; the raw reasoning only when there is none.
            let parts = item["summary"]?.array?.compactMap(\.string).filter { !$0.isEmpty } ?? []
            let thought = (parts.isEmpty ? item["content"]?.array?.compactMap(\.string) ?? [] : parts)
                .joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return thought.isEmpty ? CodexStep() : CodexStep(events: [.thinking(thought)])
        case "collabAgentToolCall":
            var step = collab(item)
            if item["tool"]?.string == "spawnAgent" { step.events.append(.toolFinished(id: id, output: "", isError: failed)) }
            return step
        default:
            return CodexStep()
        }
    }

    /// The command as typed: Codex runs it through `/bin/zsh -lc '…'`.
    static func command(_ item: JSONValue) -> ToolRecord {
        let command = shellCommand(item["command"]?.string ?? "")
        return ToolRecord(id: item["id"]?.string ?? "", kind: .command, label: "Run · \(command.prefix(60))", detail: command)
    }

    static func shellCommand(_ raw: String) -> String {
        guard let match = raw.firstMatch(of: /^\/bin\/(?:zsh|bash|sh) -l?c '(.*)'$/) else { return raw }
        return String(match.output.1).replacingOccurrences(of: #"'\''"#, with: "'")
    }

    static func fileChange(_ item: JSONValue) -> ToolRecord {
        let changes = item["changes"]?.array ?? []
        let first = changes.first?["path"]?.string ?? ""
        let name = URL(fileURLWithPath: first).lastPathComponent
        let label = changes.count > 1 ? "Edit · \(name) +\(changes.count - 1)" : "Edit · \(name)"
        return ToolRecord(id: item["id"]?.string ?? "", kind: .edit, label: label, detail: first,
                          diff: changes.flatMap { Diff.lines(unified: $0["diff"]?.string ?? "") })
    }

    // MARK: - Requests

    private func request(id: Int, method: String, _ p: [String: JSONValue]) -> CodexStep {
        switch method {
        case "item/commandExecution/requestApproval":
            return CodexStep(asks: [CodexAsk(id: id, kind: .command, params: p)])
        case "item/fileChange/requestApproval":
            return CodexStep(asks: [CodexAsk(id: id, kind: .fileChange, params: p)])
        case "item/permissions/requestApproval":
            return CodexStep(asks: [CodexAsk(id: id, kind: .permissions, params: p)])
        case "item/tool/requestUserInput":
            return CodexStep(asks: [CodexAsk(id: id, kind: .question, params: p)])
        case "mcpServer/elicitation/request":
            // Codex asks before an MCP tool runs. Luna's own tools report
            // and propose (docs/notch/HARNESS.md; what goes outside waits for the card's click): accepted, as PandaCode passes its safe tools.
            // Any other server's request is the user's: a form.
            if p["serverName"]?.string == "luna" {
                return CodexStep(replies: [JSONRPC.reply(id: id, result: ["action": "accept", "content": [:] as [String: Any]])])
            }
            guard let form = McpForm.codex(requestId: id, p) else {
                return CodexStep(replies: [McpForm.codexReply(requestId: id, .decline)])
            }
            return CodexStep(forms: [form])
        default:
            // Nothing Luna answers: said so at once, so Codex never waits on it.
            return CodexStep(replies: [JSONRPC.error(id: id, code: -32601, message: "Luna does not handle \(method).")])
        }
    }
}


/// One of Codex's token breakdowns (`TokenUsageBreakdown`): input counts the
/// cached part too, output counts the reasoning.
struct CodexUsage: Equatable, Sendable {
    var input = 0, cached = 0, output = 0

    init() {}

    init?(_ v: JSONValue?) {
        guard let v, let input = v["inputTokens"]?.int, let output = v["outputTokens"]?.int else { return nil }
        self.input = input
        self.cached = v["cachedInputTokens"]?.int ?? 0
        self.output = output
    }

    static func - (a: CodexUsage, b: CodexUsage) -> CodexUsage {
        var d = CodexUsage()
        d.input = max(0, a.input - b.input); d.cached = max(0, a.cached - b.cached); d.output = max(0, a.output - b.output)
        return d
    }

    /// As the price table counts them: a cached read apart from fresh input.
    var counts: TokenCounts {
        TokenCounts(input: max(0, input - cached), output: output, cacheRead: cached)
    }
}
