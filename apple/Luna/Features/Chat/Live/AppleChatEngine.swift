import Foundation
import FoundationModels
import NaturalLanguage
import BuddyEngine

/// The chat on Apple's models: the on-device one, or Private Cloud Compute
/// on macOS 27. One `LanguageModelSession` holds the conversation; a move
/// from one model to the other starts the new session from its transcript.
@MainActor
final class AppleChatEngine: ChatEngine {
    private var session: LanguageModelSession?
    private var sessionEngine: AssistantEngine?
    /// Which window or file has gone out, so each goes once.
    private var contexts = ChatContextLedger()
    /// Sessions built, which the test host keeps at zero.
    private(set) var sessionsMade = 0
    /// The message being answered: readWindow reads only when it points at
    /// the window (`Deixis`).
    private var currentQuery = ""
    private let state: IslandState
    private let pomodoro: PomodoroEngine
    private let snap: SnapService
    /// Told which topic `lunaStatus` answered; `AssistantService` sets it to its own `told`.
    var told: @MainActor (LunaStatus.Topic) -> Void = { _ in }

    init(state: IslandState = .shared, pomodoro: PomodoroEngine = .shared, snap: SnapService = .shared) {
        self.state = state
        self.pomodoro = pomodoro
        self.snap = snap
    }

    func reset() {
        session = nil
        sessionEngine = nil
        contexts.reset()
    }

    func prewarm(for persona: ChatPersona) {
        guard !HookServer.isTestHost, SystemLanguageModel.default.availability == .available else { return }
        if sessionEngine == nil {
            session = try? make(.onDevice, carrying: nil, persona: persona)
            sessionEngine = .onDevice
        }
        session?.prewarm()
    }

    func stream(_ turn: ChatTurn) -> AsyncThrowingStream<ChatChunk, Error> {
        AsyncThrowingStream { continuation in
            let task = Task { @MainActor in
                do {
                    try await self.answer(turn, into: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Self.mapped(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - A reply

    private func answer(_ turn: ChatTurn, into continuation: AsyncThrowingStream<ChatChunk, Error>.Continuation,
                        retried: Bool = false) async throws {
        guard !HookServer.isTestHost else { throw ChatEngineError.noModelInTests }
        currentQuery = turn.query
        let context = contexts.take(turn.context)
        do {
            let prompt = try await prompt(for: turn, context: context)
            let session = try session(for: turn)
            var last: BuddyReply.PartiallyGenerated?
            for try await snapshot in session.streamResponse(to: prompt, generating: BuddyReply.self) {
                last = snapshot.content
                continuation.yield(ChatChunk(text: snapshot.content.text ?? ""))
            }
            continuation.yield(ChatChunk(text: last?.text ?? "", mood: last?.mood))
        } catch {
            contexts.undo()
            // The conversation outgrew the model: once, start over with this question alone.
            guard !retried, Self.isTooLong(error) else { throw error }
            reset()
            try await answer(turn, into: continuation, retried: true)
        }
    }

    private func prompt(for turn: ChatTurn, context: PromptContext?) async throws -> String {
        let contextTokens = await Self.contextTokens(for: turn.engine)
        let budget = Self.characterBudget(contextTokens: contextTokens)
        var context = context
        // A window's text is cut in the model's own tokens, at a sentence end.
        if case let .window(app, title, url, text?) = context {
            let fitted = await ContextBudget.fit(text.text, tokens: ContextBudget.tokens(forContext: contextTokens),
                                                 count: Self.counter(for: turn.engine))
            var kept = text
            kept.text = fitted.text
            kept.cut = text.cut || fitted.cut
            context = .window(appName: app, title: title, url: url, text: kept)
        }
        var fileText: String?
        if case .file(_, let url?) = context {
            guard Self.kind(of: url) == .text else { throw ChatEngineError.needsClaude }
            fileText = await Task.detached(priority: .userInitiated) { try? String(contentsOf: url, encoding: .utf8) }.value
            guard fileText != nil else { throw ChatEngineError.needsClaude }
        }
        return Self.withLanguageNote(Self.prompt(query: turn.query, context: context, fileText: fileText, budget: budget),
                                     query: turn.query)
    }

    private func session(for turn: ChatTurn) throws -> LanguageModelSession {
        switch Self.step(from: sessionEngine, to: turn.engine) {
        case .keep:
            if let session { return session }
            fallthrough
        case .start:
            session = try make(turn.engine, carrying: nil, persona: turn.persona)
        case .carry:
            session = try make(turn.engine, carrying: session?.transcript, persona: turn.persona)
        }
        sessionEngine = turn.engine
        return session!
    }

    private func make(_ engine: AssistantEngine, carrying transcript: Transcript?, persona: ChatPersona) throws -> LanguageModelSession {
        sessionsMade += 1
        let instructions = Self.instructions(for: persona)
        let tools = liveTools()
        if engine == .privateCloud {
            guard #available(macOS 27, *) else { throw ChatEngineError.privateCloudUnavailable }
            let model = PrivateCloudComputeLanguageModel()
            if let transcript { return LanguageModelSession(model: model, tools: tools, transcript: transcript) }
            return LanguageModelSession(model: model, tools: tools, instructions: instructions)
        }
        if let transcript { return LanguageModelSession(model: .default, tools: tools, transcript: transcript) }
        return LanguageModelSession(model: .default, tools: tools, instructions: instructions)
    }

    /// The chat's two tools, on the app's own data. A window the tool read
    /// counts as sent, so the next turn does not send its text again.
    private func liveTools() -> [any Tool] {
        Self.tools(
            status: { [state, pomodoro, snap] in
                LunaStatus.live(state, engine: pomodoro, desks: snap.desks?.desks ?? [])
            },
            told: { [weak self] in self?.told($0) },
            pointed: { [weak self] in Deixis.pointsAtWindow(self?.currentQuery ?? "") },
            // A dropped file is what "this" is, as much as a window's text read.
            attached: { [state] in NotchChat.holdsContent(state.promptContext) },
            read: { [weak self, state] part in
                let read = await ReadWindowTool.reading(part, from: ReadWindowTool.target(in: state), into: state)
                if case .success = read { _ = self?.contexts.take(state.promptContext) }
                return read
            })
    }

    /// Exactly two, as TN3193 advises a session on device (five at most).
    /// Actions are not tools: they run only on the user's confirm.
    nonisolated static func tools(status: @escaping @MainActor @Sendable () async -> LunaStatus,
                                  told: @escaping @MainActor @Sendable (LunaStatus.Topic) -> Void = { _ in },
                                  pointed: @escaping @MainActor @Sendable () -> Bool,
                                  attached: @escaping @MainActor @Sendable () -> Bool = { false },
                                  read: @escaping @MainActor @Sendable (ReadWindowTool.Part) async -> Result<WindowText, WindowReader.Refusal>)
    -> [any Tool] {
        [ReadWindowTool(pointed: pointed, attached: attached, read: read), LunaStatusTool(read: status, told: told)]
    }

    /// The model's context, in tokens: asked of the system where it can say.
    private static func contextTokens(for engine: AssistantEngine) async -> Int {
        if engine == .privateCloud, #available(macOS 27, *) {
            return (try? await PrivateCloudComputeLanguageModel().contextSize) ?? privateCloudTokens
        }
        if #available(macOS 26.4, *) { return SystemLanguageModel.default.contextSize }
        return onDeviceTokens
    }

    /// Counts a prompt's tokens as the model does, where the system can say
    /// (on device, macOS 26.4 on); elsewhere about three characters a token.
    private static func counter(for engine: AssistantEngine) -> @Sendable (String) async -> Int {
        if engine == .onDevice, #available(macOS 26.4, *) {
            return { text in (try? await SystemLanguageModel.default.tokenCount(for: text)) ?? ContextBudget.estimate(text) }
        }
        return { ContextBudget.estimate($0) }
    }

    // MARK: - What it decides

    /// The on-device context before macOS 26.4 could say, and a floor for
    /// Private Cloud's when it cannot.
    nonisolated static let onDeviceTokens = 4_096
    nonisolated static let privateCloudTokens = 16_384

    /// The window or file is sent as text: an Apple engine reads text files
    /// for now, and leaves PDFs and images to Claude.
    enum FileKind: Equatable { case text, needsClaude }

    nonisolated static func kind(of url: URL) -> FileKind {
        ["pdf", "png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp"].contains(url.pathExtension.lowercased())
            ? .needsClaude : .text
    }

    /// What follows a file cut to the budget, so the model knows it saw part.
    nonisolated static let cutNote = "[The rest of the file is left out: it is too long to read here.]"

    /// About three characters a token, and half the context for what the
    /// user sends: the rest holds the instructions, the conversation and the reply.
    nonisolated static func characterBudget(contextTokens: Int) -> Int { contextTokens * 3 / 2 }

    /// Whether a question and its window or file fit the on-device model.
    nonisolated static func fits(query: String, contextLength: Int, contextTokens: Int) -> Bool {
        query.count + contextLength <= characterBudget(contextTokens: contextTokens)
    }

    nonisolated static func prompt(query: String, context: PromptContext?, fileText: String?, budget: Int) -> String {
        switch context {
        case nil:
            return query
        case let .window(app, title, url, text):
            let line = "Context — App: \(app), Window: \(title)" + (url.map { ", URL: \($0)" } ?? "")
            guard let text else { return line + "\n\n" + query }
            let cut = text.cut || text.text.count > budget
            let body = String(text.text.prefix(budget)) + (cut ? "\n" + ContextBudget.cutNote : "")
            return "\(line)\n\n\(heading(for: text)):\n\(body)\n\n\(query)"
        case let .file(name, _):
            guard let fileText else { return "File: \(name)\n\n\(query)" }
            let body = fileText.count > budget ? String(fileText.prefix(budget)) + "\n" + cutNote : fileText
            return "File: \(name)\n\(body)\n\n\(query)"
        }
    }

    /// What the text of a window is called before it: "Page text from Safari".
    nonisolated static func heading(for text: WindowText) -> String {
        switch text.kind {
        case .page:      "Page text from \(text.appName)"
        case .selection: "Selected text from \(text.appName)"
        case .document:  "Document text from \(text.appName)"
        case .code:      "Code from \(text.appName)"
        }
    }

    /// The language to answer in, named in the turn itself: filling the
    /// reply's schema, the on-device model answered Portuguese questions in
    /// English whatever the instructions said. Nil when the question is too
    /// short to tell (one word, no letters) or the guess is unsure.
    nonisolated static func languageNote(for query: String) -> String? {
        let words = query.split(whereSeparator: \.isWhitespace).filter { $0.contains(where: \.isLetter) }
        guard words.count >= 2 else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(query)
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first, confidence >= 0.5,
              let name = Locale(identifier: "en").localizedString(forLanguageCode: language.rawValue) else { return nil }
        return "(Reply in \(name).)"
    }

    /// `prompt` with the language note for `query` after it, when there is one.
    nonisolated static func withLanguageNote(_ prompt: String, query: String) -> String {
        languageNote(for: query).map { "\(prompt)\n\n\($0)" } ?? prompt
    }

    /// Who answers, and how. No web search: this model has none.
    nonisolated static func instructions(for persona: ChatPersona) -> String {
        let whose = persona.userName.isEmpty ? "the Mac of the person using it" : "\(persona.userName)'s Mac"
        return """
        You are \(persona.buddy.displayName), a small companion who lives in the notch of \(whose). \
        Help with questions, writing, code, and the window or file the user shows you. \
        If you do not know something, say so rather than guess. \
        Respond in the user's language, briefly unless asked for more. \
        No markdown formatting (no **, no ##, no bullet dashes). Use plain text with line breaks. \
        Use lunaStatus for the user's sessions, calendar, focus, pull requests, deploys and desks; \
        use readWindow only when they point at the window in front.
        """
    }

    /// What becomes of the session when the router picks `wanted`.
    enum SessionStep: Equatable { case keep, start, carry }

    nonisolated static func step(from current: AssistantEngine?, to wanted: AssistantEngine) -> SessionStep {
        guard let current else { return .start }
        return current == wanted ? .keep : .carry
    }

    // MARK: - Errors

    /// The framework's errors, as the chat says them. macOS 27 renamed most
    /// of them: both spellings are read.
    nonisolated static func mapped(_ error: Error) -> Error {
        if error is ChatEngineError || error is CancellationError { return error }
        if #available(macOS 27, *) {
            if let cloud = error as? PrivateCloudComputeLanguageModel.Error {
                if case .quotaLimitReached(let quota) = cloud { return ChatEngineError.privateCloudQuota(resetDate: quota.resetDate) }
                return ChatEngineError.privateCloudUnavailable
            }
            if let model = error as? LanguageModelError {
                if case .guardrailViolation = model { return ChatEngineError.refused }
                if case .refusal = model { return ChatEngineError.refused }
            }
        }
        if let generation = error as? LanguageModelSession.GenerationError {
            if case .guardrailViolation = generation { return ChatEngineError.refused }
            if case .refusal = generation { return ChatEngineError.refused }
        }
        return ChatEngineError.failed(error.localizedDescription)
    }

    nonisolated private static func isTooLong(_ error: Error) -> Bool {
        if #available(macOS 27, *), let model = error as? LanguageModelError, case .contextSizeExceeded = model { return true }
        if let generation = error as? LanguageModelSession.GenerationError, case .exceededContextWindowSize = generation { return true }
        return false
    }
}
