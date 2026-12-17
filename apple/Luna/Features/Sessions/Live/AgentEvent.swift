import Foundation

/// A request the agent cannot act on until the user answers, as its session
/// shows it: a mirror of the one `HookServer` holds, answered only there.
struct AgentApproval: Equatable, Sendable, Identifiable {
    enum Kind: Equatable, Sendable { case command, fileChange, plan }
    /// The hold's own id (`ApprovalInfo.id`).
    let id: String
    let kind: Kind
    /// The command, or the files, as one line.
    let detail: String
    let reason: String?
    /// A plan's Markdown (`ExitPlanMode`), read in the window's Docs.
    var plan: String? = nil

    init(id: String, kind: Kind, detail: String, reason: String?, plan: String? = nil) {
        self.id = id; self.kind = kind; self.detail = detail; self.reason = reason; self.plan = plan
    }

    /// The held request, as the session and the board's card name it; a
    /// plan by its first heading.
    init(held: ApprovalInfo) {
        if let plan = held.plan {
            self.init(id: held.id.uuidString, kind: .plan, detail: SessionDocs.title(of: plan) ?? "Plan", reason: nil, plan: plan)
        } else {
            self.init(id: held.id.uuidString, kind: held.tool == "Bash" ? .command : .fileChange, detail: held.command, reason: nil)
        }
    }
}

/// What a turn cost, as the agent counted it.
struct TurnSummary: Equatable, Sendable {
    var costUSD: Double? = nil
    var durationMs: Int? = nil
    var model: String? = nil
    /// What the turn used, when the agent counts tokens and not money
    /// (Codex's `thread/tokenUsage/updated`): a · API run's spend is costed
    /// from it at Luna's estimated rates (`HarnessSpendMeter`).
    var tokens: TokenCounts? = nil
}

/// One line of a change. `Diff` makes them (slice 2).
struct DiffLine: Equatable, Sendable {
    enum Mark: Equatable, Sendable { case same, added, removed, hunk }
    let mark: Mark
    let text: String
}

/// What a write carried, so a doc's versions can be rebuilt (the inspector's
/// Docs): a whole text, an edit's strings, a plan, the task list.
enum DocWrite: Equatable, Sendable, Codable {
    case whole(String)
    case replace(old: String, new: String, all: Bool)
    /// Claude's `ExitPlanMode`: the plan's Markdown.
    case plan(String)
    /// Claude's `TodoWrite`, as a Markdown checklist.
    case tasks(String)
}

/// One tool call, as the thread shows it: a label, then what came back.
struct ToolRecord: Equatable, Sendable, Identifiable {
    enum Kind: Equatable, Sendable { case command, edit, read, other }
    let id: String
    var kind: Kind
    /// "Run · npm test", "Edit · App.swift", "Read · README.md".
    let label: String
    /// The command line, or the file's path.
    var detail: String
    /// For an edit: what changed, ready to draw.
    var diff: [DiffLine] = []
    /// Command output or the tool's reply, once it has one.
    var output: String? = nil
    var isError = false
    var finished = false
    /// For an `Agent` call: the subagent it started, as it goes.
    var subagent: SubagentSnapshot? = nil
    /// When the call began and ended, on Luna's clock as the events arrive.
    var startedAt: Date? = nil
    var endedAt: Date? = nil
    /// A command's exit status, when the agent says it: Codex always,
    /// Claude only on a failure ("Exit code 65").
    var exitCode: Int? = nil
    /// The text a Write, an Edit, a plan or the task list carried.
    var write: DocWrite? = nil

    /// How long it ran, once it has ended.
    var duration: TimeInterval? {
        guard let startedAt, let endedAt else { return nil }
        return max(0, endedAt.timeIntervalSince(startedAt))
    }

    /// The exit status at the head of a failed command's output, as Claude
    /// Code writes it: "Exit code 65", or "Error: Exit code 1".
    nonisolated static func exitCode(inOutput output: String) -> Int? {
        let first = output.prefix { !$0.isNewline }.trimmingCharacters(in: .whitespaces)
        let head = first.hasPrefix("Error: ") ? first.dropFirst("Error: ".count) : first[...]
        guard head.hasPrefix("Exit code ") else { return nil }
        return Int(head.dropFirst("Exit code ".count).prefix { $0.isNumber || $0 == "-" })
    }
}

/// A slash command or skill the session can run.
struct AgentCommand: Equatable, Sendable, Identifiable {
    let name: String
    let description: String
    let isSkill: Bool
    /// Codex skills carry their path; Claude's commands do not.
    var path: String? = nil
    /// The palette's glyph when it is not a command: a file, a folder, an issue.
    var symbol: String? = nil
    /// An `@` mention's ticket, pull request, issue or thread (`SessionMentions`).
    var mention: MentionRef? = nil
    /// A saved prompt under `/` (`PromptSnippet`): picking it puts its words in the draft.
    var snippet: UUID? = nil
    var id: String { name }
}

/// What a transport reports, in order.
enum AgentEvent: Equatable, Sendable {
    /// The agent's own id for the session, reusable to resume it later.
    case started(sessionId: String)
    /// Models the agent offers, when it says (Codex); Claude's are built in.
    case models([AgentModel])
    /// Slash commands and skills the session can run, when it says.
    case commands([AgentCommand])
    /// What the CLI offers this session: models with their efforts, commands
    /// with their descriptions (Claude's `initialize`).
    case catalog(models: [AgentModel], commands: [AgentCommand])
    /// A new assistant message began: the pieces that follow are its own.
    case messageStarted(id: String)
    /// A piece of the reply being written.
    case textDelta(String)
    /// The agent's own reasoning, whole once its block ends (Claude's `thinking`, Codex's `reasoning`).
    case thinking(String)
    /// A whole assistant message (the deltas, settled).
    case message(String)
    /// A tool call began.
    case toolStarted(ToolRecord)
    /// A row already shown, with more of its input (it streams in).
    case toolUpdated(ToolRecord)
    /// Its result: output (or the error text), by the call's id, and a
    /// command's exit status when the agent gives one.
    case toolFinished(id: String, output: String, isError: Bool, exitCode: Int? = nil)
    case turnEnded(TurnSummary)
    /// An MCP server asks the user for input; then it is answered or withdrawn.
    case form(McpForm)
    case formClosed(id: String)
    /// A subagent's row, as it goes: rides on its `Agent` call's row.
    case subagent(SubagentSnapshot)
    /// A message sent mid-turn (`AgentTransport.steer`): the agent took it,
    /// or the run ended without taking it.
    case steer(id: UUID, delivered: Bool)
    /// Tokens the context holds now and, once the agent says, how many it can.
    case usage(usedTokens: Int, contextWindow: Int?)
    /// The agent is summarising its context; then it has.
    case compacting, compacted
    /// A hook refused the prompt before the agent saw it, in the hook's words.
    case promptRefused(String)
    /// The agent's plan as it stands (`SessionPlan`): Claude's `TodoWrite`, Codex's `turn/plan/updated`, Apple's checklist.
    case plan([PlanStep])
    /// A background process the agent started, or one that ended (`SessionProcess`): Claude's background tasks.
    case process(SessionProcess)
    case processEnded(id: String, status: SessionProcess.Status)
    /// The agent's account hit a limit; it lifts at `resetsAt` when known.
    case limited(resetsAt: Date?)
    /// Claude's `rate_limit_event` for any status: which window, refused or
    /// not, and when it resets. No percentage: only the mod's measure has one.
    case planLimit(kind: String?, rejected: Bool, resetsAt: Date?)
    /// Codex's plan windows with their percentages, as its app-server reports
    /// them (`account/rateLimits/updated`): the 5-hour and the weekly.
    case accountLimits([RateLimitWindow])
    case failed(String)
    case exited(Int32)
    /// The agent's own name for the session, when it keeps one (Codex's
    /// thread name: on starting or resuming it, and `thread/name/updated`).
    case named(String?)
    /// What the run's start message says: version, MCP servers, skills (Claude's `system/init`).
    case details(SessionDetails)
    /// What fills the context, by category (Claude's `get_context_usage`).
    case context(ContextBreakdown)
}
