import Foundation

/// The chat on Claude: through the user's own Anthropic key, or Claude
/// Code's sign-in (Settings → Assistant), read at each turn. Its replies
/// arrive whole, as one chunk; Claude picks no mood.
@MainActor
final class ClaudeChatEngine: ChatEngine {
    private let service: ClaudeService
    private let access: () -> AssistantAccess
    private let cli = CLIConversation(kind: .claudeCode)

    init(service: ClaudeService = .shared, state: IslandState = .shared, access: (() -> AssistantAccess)? = nil) {
        self.service = service
        self.access = access ?? { state.assistantAccounts.claude }
    }

    func reset() {
        service.clearConversation()
        cli.reset()
    }

    func stream(_ turn: ChatTurn) -> AsyncThrowingStream<ChatChunk, Error> {
        let service = service, cli = cli, onKey = access() == .apiKey
        return .whole {
            if onKey { return try await service.reply(to: turn.query, context: turn.context, persona: turn.persona) }
            return try await cli.reply(to: turn)
        }
    }
}

/// The chat on Codex: through the user's own OpenAI key (the Responses API),
/// or Codex's sign-in, read at each turn. Its replies arrive whole.
@MainActor
final class CodexChatEngine: ChatEngine {
    private let service: OpenAIService
    private let accounts: () -> AssistantAccounts
    private let cli = CLIConversation(kind: .codex)

    init(service: OpenAIService = .shared, state: IslandState = .shared, accounts: (() -> AssistantAccounts)? = nil) {
        self.service = service
        self.accounts = accounts ?? { state.assistantAccounts }
    }

    func reset() {
        service.clearConversation()
        cli.reset()
    }

    func stream(_ turn: ChatTurn) -> AsyncThrowingStream<ChatChunk, Error> {
        let service = service, cli = cli, accounts = accounts()
        return .whole {
            guard accounts.codex == .apiKey else { return try await cli.reply(to: turn) }
            return try await service.reply(to: turn.query, context: turn.context, persona: turn.persona, model: accounts.openAIModel).text
        }
    }
}

/// One conversation with a CLI: its id to resume, and which context has
/// gone, so a window or file is sent once.
@MainActor
final class CLIConversation {
    let kind: AgentKind
    private var session: String?
    private var contexts = ChatContextLedger()

    init(kind: AgentKind) { self.kind = kind }

    func reset() {
        session = nil
        contexts.reset()
    }

    func reply(to turn: ChatTurn) async throws -> String {
        let context = contexts.take(turn.context)
        let system = ClaudeService.systemPrompt(buddy: turn.persona.buddy, userName: turn.persona.userName)
        do {
            let (prompt, images) = try CLIChat.prompt(turn.query, context: context, images: kind == .codex)
            let reply: CLIChat.Reply
            if kind == .codex {
                reply = try CLIChat.codexReply(try await CLIChat.run(kind, CLIChat.codexArguments(instructions: system, resume: session, images: images), input: prompt))
            } else {
                reply = try CLIChat.claudeReply(try await CLIChat.run(kind, CLIChat.claudeArguments(system: system, resume: session), input: prompt))
            }
            session = reply.session ?? session
            return reply.text
        } catch {
            contexts.undo()
            throw error
        }
    }
}

extension AsyncThrowingStream where Element == ChatChunk, Failure == Error {
    /// A reply that arrives whole: one chunk, then the end.
    @MainActor static func whole(_ answer: @escaping @MainActor () async throws -> String) -> Self {
        AsyncThrowingStream { continuation in
            let task = Task { @MainActor in
                do {
                    continuation.yield(ChatChunk(text: try await answer()))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
