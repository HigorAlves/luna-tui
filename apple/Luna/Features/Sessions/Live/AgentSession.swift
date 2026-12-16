import Foundation
import LunaCore
import Observation
import BuddyEngine

/// One line of a session's transcript: the user's, the agent's, or a tool call.
struct AgentMessage: Identifiable, Equatable, Sendable {
    /// `thought`: the agent's reasoning before a reply; `marker`: where the session changed
    /// course (`ThreadMarker`). Both drawn by the session tools only.
    enum Role: Equatable, Sendable { case user, assistant, tool, thought, marker }
    /// A message of the user's not yet taken: sent into the turn under way,
    /// or queued for the next one.
    enum Waiting: Equatable, Sendable { case steering, queued }
    let role: Role
    var text: String
    var tool: ToolRecord? = nil
    var waiting: Waiting? = nil
    /// What the user's message named with `@` (`SessionMentions`): drawn as cards under it.
    var mentions: [SessionMention] = []
    /// The folder's files as they stood before this prompt's turn (`SessionCheckpoints`): what Rewind puts back.
    var checkpoint: String? = nil
    /// Images the message carried (`SessionImages`): thumbnails in its bubble.
    var images: [URL] = []
    /// When it was sent or arrived: the time under it.
    var sentAt: Date? = nil
    /// A marker's kind; its words are the text.
    var markerKind: ThreadMarker.Kind? = nil
    let id: UUID
    init(role: Role, text: String, tool: ToolRecord? = nil, waiting: Waiting? = nil, mentions: [SessionMention] = [], id: UUID = UUID()) {
        self.role = role; self.text = text; self.tool = tool; self.waiting = waiting; self.mentions = mentions; self.id = id
        self.sentAt = Date()
    }

    init(marker: ThreadMarker) {
        self.init(role: .marker, text: marker.words)
        markerKind = marker.kind
    }
}

enum AgentStatus: Equatable, Sendable {
    case starting, idle, working, approval, question, ended
    case failed(String)

    var label: String {
        switch self {
        case .starting: "Starting"
        case .idle:     "Idle"
        case .working:  "Working"
        case .approval: "Needs approval"
        case .question: "Needs an answer"
        case .ended:    "Ended"
        case .failed:   "Failed"
        }
    }

    /// The buddy's state for it, so the page and the island agree.
    var botState: BotState {
        switch self {
        case .starting, .idle: .idle
        case .working:         .working
        case .approval:        .approval
        case .question:        .question
        case .ended:           .finished
        case .failed:          .error
        }
    }

    var hex: String { botState.hex }
}

/// A session Luna runs, as the Agents window lists it.
struct AgentSession: Identifiable, Equatable, Sendable {
    /// Rows a session keeps: two hundred unless Settings → Sessions says otherwise.
    static var maxMessages: Int { SessionsSettings.rowsKept() }
    let id: UUID
    let kind: AgentKind
    let cwd: URL
    /// The first prompt's first line; the folder's name until there is one;
    /// the user's name for it once renamed.
    var title: String
    /// The user named it (`AgentSessionStore.rename`, or `/rename` in a
    /// terminal): Claude Code's name and the first prompt no longer title it.
    var renamed = false
    /// The name it has without one of the user's: Claude Code's own
    /// (`ai-title`), else the first prompt's line.
    var autoTitle: String? = nil
    /// The names it had, kept a week so Search still finds it by them.
    var previousTitles: [SessionName.Previous] = []
    /// The last `custom-title` Luna saw in or wrote to its transcript: one it
    /// hasn't seen is a `/rename` from the terminal.
    var seenCustomTitle: String? = nil
    var status: AgentStatus = .starting
    /// Claude's permission mode or Codex's sandbox.
    var mode: String
    /// A turn ended while the row was not selected.
    var unread = false
    /// The prompt of the first turn that ended while the session wasn't shown:
    /// the away summary starts there (`AwaySummary`); taken as the row opens.
    var unseenFrom: UUID? = nil
    /// The agent's plan as it last said it: the plan strip over the composer.
    var plan: [PlanStep] = []
    /// Sessions that are branches of one conversation (Edit and resend): ‹ 1 of 2 › in the header.
    var branchGroup: UUID? = nil
    /// What the agent left running in the background: the inspector's Processes.
    var processes: [SessionProcess] = []
    /// One prompt on several engines (`CompareRunner`): the runs side by side, and the folder Keep this one applies to.
    var compareGroup: UUID? = nil
    var compareBase: URL? = nil
    /// The agent's own id (Claude's session id, Codex's thread id); resumes it.
    var agentSessionId: String? = nil
    var messages: [AgentMessage] = []
    /// Prompts a rewind dropped, newest last: ↑ recall and Sent messages still offer them (`SentPrompt`).
    var rewound: [SentPrompt] = []
    /// The user's note on the session (Labs: Session tools): theirs only, kept with it, never sent.
    var note: String? = nil
    /// The approval `HookServer` holds for this session, mirrored: answered
    /// only there (the notch's card, the window's), never through the session.
    var pendingApproval: AgentApproval? = nil
    var costUSD: Double? = nil
    /// The model that answered last, as the agent named it.
    var model: String? = nil
    /// What the user picked in the composer; nil = the agent's default.
    var chosenModel: String? = nil
    /// low … max for Claude, the model's own words for Codex; nil = default.
    var effort: String? = nil
    var models: [AgentModel] = []
    /// Slash commands and skills the session can run, for the palette.
    var commands: [AgentCommand] = []
    var lastTurn: TurnSummary? = nil
    /// When the last turn ended, in memory: how long the prompt cache has been cold (`ColdCache`).
    var turnEndedAt: Date? = nil
    var lastActivity = Date()
    /// Whether the newest assistant message is still being written.
    var streaming = false
    /// Messages waiting for the next turn, oldest first (their ids).
    var queue: [UUID] = []
    /// What goes to the agent after a waiting message's words (what `#N`
    /// are), by message: it rides with the message whenever it is taken.
    var waitingContext: [UUID: String] = [:]
    /// The line waits for the user: the turn was stopped, or it failed. The
    /// next message sent, or Send now, takes it up again.
    var queueHeld = false
    /// A failed turn tried again by itself (Labs: Session tools, `RunFailure`): the next try and when.
    var retry: RunRetry? = nil
    /// A pull request the user linked from the branch menu.
    var linkedPullRequest: URL? = nil
    /// The token saver's packs for this session, and what was last said of them.
    var saver = TokenSaver.State()
    /// An MCP server's form waiting on the user.
    var pendingForm: McpForm? = nil
    /// A fork's earlier conversation, carried by its first message.
    var handoff: String? = nil
    /// Tokens the context holds, and how many it can once the agent says.
    var contextUsed: Int? = nil
    var contextWindow: Int? = nil
    /// What the run's start message said, and what fills its context by
    /// category, as last asked (the Session tab; in memory only).
    var details: SessionDetails? = nil
    var breakdown: ContextBreakdown? = nil
    /// The agent is summarising its context.
    var compacting = false
    /// The account's limit was hit; it lifts then, when the agent says. A
    /// turn that ends well, or any event once that time has passed, clears it.
    var limited = false
    var limitedUntil: Date? = nil
    /// Deny rules every turn of this session starts with (a Git agent's: no
    /// merge, close, review or `gh api`). Kept with the session, so a
    /// relaunch, a wake or a fork keeps them.
    var denied: [String] = []
    /// The engine choice it runs on (`HarnessChoice`): who pays for every
    /// turn. Nil = its CLI's sign-in, as every session before the five choices.
    var harness: HarnessChoice? = nil
    /// Its shelf in the sidebar (Labs: Session tools, `SessionShelves`).
    var pinned = false
    var snoozedUntil: Date? = nil
    var parked = false
    /// Armed by your click (Labs: Session tools): closes to Previous once a turn ends idle (`AutoClose`).
    var closesWhenDone = false
    /// The names of the secrets the user gave this session (`SessionSecrets`): names only.
    var secretNames: [String] = []
    /// One send your click armed (`ArmedSend`): it goes by itself at its time.
    var armed: ArmedSend? = nil
    /// Autopilot (`Autopilot`): off by default; what it did, counted.
    var autopilot = Autopilot.Settings()
    var autopilotLog = Autopilot.Log()
    /// A side question's fork (Labs: Session tools, `SideQuestion`): the session it asks beside. Hidden from
    /// the sidebar and the notch, never saved; Discard deletes it.
    var sideOf: UUID? = nil
    /// When its last turn started working.
    var turnStartedAt: Date? = nil
    /// A coordinator (Labs: Session tools, `ThreadReports`): it proposes threads and keeps a Work list.
    var leads = false
    /// A thread's coordinator: its reports go there, its held cards are relayed there.
    var coordinator: UUID? = nil
    /// A coordinator's Work list (`work_update`, `WorkItems`).
    var work: [WorkItem] = []

    /// Who pays for its turns, as its transport is told.
    var billing: AgentBilling { harness?.billing ?? .subscription }

    /// The mode a session starts in: Claude's Standard, Codex's sandbox,
    /// Apple's runner asking before each write.
    nonisolated static func defaultMode(_ kind: AgentKind) -> String {
        switch kind {
        case .claudeCode, .apple, .opencode: "default"
        case .codex: "workspace-write"
        }
    }

    /// The status as words; a plan waiting on you is "Plan ready".
    var statusLabel: String { pendingApproval?.kind == .plan ? "Plan ready" : status.label }

    /// The agent is busy with a turn: it works, or waits on the user.
    var isBusy: Bool { [.working, .approval, .question].contains(status) }

    init(id: UUID, kind: AgentKind, cwd: URL, title: String? = nil, mode: String? = nil, agentSessionId: String? = nil) {
        self.id = id; self.kind = kind; self.cwd = cwd
        self.title = title ?? cwd.lastPathComponent
        self.mode = mode ?? Self.defaultMode(kind)
        self.agentSessionId = agentSessionId
    }
}
