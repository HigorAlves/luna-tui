import Foundation
import LunaCore

/// One session of one agent, over whatever channel that agent offers.
/// Every call returns at once or throws; progress arrives on `events`.
protocol AgentTransport: AnyObject, Sendable {
    var events: AsyncStream<AgentEvent> { get }
    /// Starts the process. `started` follows on `events`.
    func start() async throws
    func send(_ text: String) async throws
    /// A new turn with images (`SessionImages`): each engine's own image input. An agent
    /// that takes none gets the words with what the images hold, or their paths.
    func send(_ text: String, images: [URL]) async throws
    /// The model for the turns that follow. May restart the process (Claude).
    func setModel(_ model: String?) async throws
    /// Claude's permission mode or Codex's sandbox for the turns that follow.
    func setMode(_ mode: String) async throws
    /// How hard the model thinks (low … max); nil = the agent's default.
    func setEffort(_ effort: String?) async throws
    func interrupt() async
    /// Ends the session. Every request it holds on `HookServer`'s queue comes
    /// off before this returns: approvals and questions are answered only
    /// there (the notch's card, the window's), never through the transport.
    func stop()
    /// Variables the process starts with on top of its own: a ticket's run
    /// gets `LUNA_TASK`. Set before `start`.
    func setEnvironment(_ environment: [String: String])
    /// Who pays for every turn: the CLI's sign-in, or a · API choice's key
    /// read from the Keychain for each spawn (`HarnessCredentials`). Set
    /// before `start`. False when the agent can't take it: the session must
    /// not start then.
    func setBilling(_ billing: AgentBilling) -> Bool
    /// Deny rules every turn starts with, over the user's own allow rules
    /// (Claude Code's `--disallowedTools`). Set before `start`. False when
    /// the agent can't enforce them: a session that needs them must not start.
    func deny(_ rules: [String]) -> Bool
    /// A message for the turn under way. False when there is none, or the
    /// agent cannot take one mid-turn: then it waits for the next turn.
    /// `.steer(id:delivered:)` follows on `events`.
    func steer(_ text: String, id: UUID) async -> Bool
    /// The user's answer to an MCP server's form (`McpForm`).
    func answer(form id: String, _ answer: McpForm.Answer) async
    /// A queued message is about to start the next turn (Claude makes no
    /// warm spare for a turn already on its way).
    func expectTurn()
    /// The session's messages, as it wakes from rest: an agent that keeps no
    /// transcript of its own (Apple's runner) carries them into its next turn.
    func carry(_ messages: [AgentMessage])
    /// The user's name for the session, for an agent that keeps names of its
    /// own (Codex's threads, `thread/name/set`), so its own lists show it.
    func setName(_ name: String) async
    /// Stops a background process the agent started (`SessionProcess`). False when it can't.
    func stopProcess(_ id: String) async -> Bool
    /// The session's secrets (Labs: Session tools, `SessionSecrets`), read at each spawn into that
    /// child's environment alone: never argv, a file or a spare's match key.
    func setSecrets(_ lookup: @escaping @Sendable () async -> [String: String])
    /// Each run asks what fills its context as it starts (Labs: Session tools; Claude only).
    func setAsksContext(_ on: Bool)
    /// Asks a live run what fills its context now (Claude only); nothing between turns.
    func askContext() async
}

extension AgentTransport {
    func send(_ text: String, images: [URL]) async throws { try await send(text + SessionImages.footer(images)) }
    func setEnvironment(_ environment: [String: String]) {}
    func setBilling(_ billing: AgentBilling) -> Bool { billing == .subscription }
    func deny(_ rules: [String]) -> Bool { rules.isEmpty }
    func steer(_ text: String, id: UUID) async -> Bool { false }
    func answer(form id: String, _ answer: McpForm.Answer) async {}
    func expectTurn() {}
    func carry(_ messages: [AgentMessage]) {}
    func setName(_ name: String) async {}
    func stopProcess(_ id: String) async -> Bool { false }
    func setAsksContext(_ on: Bool) {}
    func setSecrets(_ lookup: @escaping @Sendable () async -> [String: String]) {}
    func askContext() async {}
}
