import Foundation
import FoundationModels

/// The names a request may use: the apps with a window on screen or parked,
/// and the saved desks. A model that can only pick from these can't name a
/// window that isn't there.
struct RequestVocabulary: Equatable, Sendable {
    var apps: [String]
    var desks: [String]
}

/// What reads a typed or spoken request into a `LunaRequest`: Apple's model,
/// or Claude when the router answers with Claude. Tests hand `AskController`
/// a fake.
@MainActor
protocol RequestModel: AnyObject {
    func understand(_ utterance: String, vocabulary: RequestVocabulary) async throws -> LunaRequest
}

/// The understander for the engine `AssistantRouter` picks, so a request is
/// read by the engine the chat would answer with. One of each, kept.
@MainActor
enum RequestModels {
    static let apple = AppleRequestModel()
    static let claude = ClaudeRequestModel()

    /// Nil when the router has no engine: Ask says it needs one. Claude reads
    /// a request with one forced tool call on the user's key; Codex, or Claude
    /// on a subscription, has no such call, so Apple reads it when it can.
    static func pick(engine: AssistantEngine?,
                     claudeOnKey: Bool = RequestModels.claudeOnKey(),
                     appleReady: Bool = SystemLanguageModel.default.availability == .available) -> RequestModel? {
        switch engine {
        case .onDevice?, .privateCloud?:   apple
        case .claude? where claudeOnKey:   claude
        case .claude?, .codex?:            appleReady ? apple : nil
        case nil:                          nil
        }
    }
}

/// Apple's on-device model. One fresh session a request: no conversation, so
/// nothing said before can steer what this request means.
@MainActor
final class AppleRequestModel: RequestModel {
    /// Sessions built, which the test host keeps at zero.
    private(set) var sessionsMade = 0

    func understand(_ utterance: String, vocabulary: RequestVocabulary) async throws -> LunaRequest {
        guard !HookServer.isTestHost else { throw ChatEngineError.noModelInTests }
        guard SystemLanguageModel.default.availability == .available else {
            throw ChatEngineError.failed("Luna Actions need Apple Intelligence or Claude.")
        }
        sessionsMade += 1
        let session = LanguageModelSession(model: .default, instructions: Self.instructions)
        do {
            let reply = try await session.respond(to: utterance, schema: try Self.schema(for: vocabulary))
            return try LunaRequest(reply.content)
        } catch {
            throw AppleChatEngine.mapped(error)
        }
    }

    /// `LunaRequest`'s own shape, with `app`, `apps` and `desk` cut down to the
    /// names on screen, parked and saved. With no names, those are plain strings, and
    /// the planner finds no such window.
    nonisolated static func schema(for vocabulary: RequestVocabulary) throws -> GenerationSchema {
        // Each choice list has its own name: two schemas of one name in a tree
        // would be read as one type.
        func names(_ name: String, _ choices: [String]) -> DynamicGenerationSchema {
            choices.isEmpty ? DynamicGenerationSchema(type: String.self) : DynamicGenerationSchema(name: name, anyOf: choices)
        }
        let root = DynamicGenerationSchema(name: "LunaRequest", properties: [
            .init(name: "intent", description: Field.intent, schema: DynamicGenerationSchema(type: LunaRequest.Intent.self), isOptional: true),
            .init(name: "scope", description: Field.scope, schema: DynamicGenerationSchema(type: LunaRequest.Scope.self), isOptional: true),
            .init(name: "style", description: Field.style, schema: DynamicGenerationSchema(type: LunaRequest.Style.self), isOptional: true),
            .init(name: "app", description: Field.app, schema: names("App", vocabulary.apps), isOptional: true),
            .init(name: "zone", description: Field.zone, schema: DynamicGenerationSchema(type: LunaRequest.Zone.self), isOptional: true),
            .init(name: "desk", description: Field.desk, schema: names("Desk", vocabulary.desks), isOptional: true),
            .init(name: "apps", description: Field.apps,
                  schema: DynamicGenerationSchema(arrayOf: names("AppItem", vocabulary.apps)), isOptional: true),
            .init(name: "minutes", description: Field.minutes, schema: DynamicGenerationSchema(type: Int.self), isOptional: true),
            .init(name: "forbidden", description: Field.forbidden,
                  schema: DynamicGenerationSchema(type: LunaRequest.Forbidden.self), isOptional: true),
        ])
        return try GenerationSchema(root: root, dependencies: [])
    }

    /// What both models are told. Fill only what was said: a guessed app
    /// would move the wrong window.
    nonisolated static let instructions = """
    You read what the user asks Luna, a Mac companion, to do with their windows and focus timer. \
    Fill only what the user said; leave everything else empty. Never guess an app, a place or a desk. \
    If they ask a question, intent is question. If they ask to approve a request, send email, close, quit, \
    delete or type something, intent is forbidden.
    """

    /// The fields' descriptions, as `LunaRequest`'s guides give them, for the
    /// two schemas built by hand (this one and Claude's tool).
    enum Field {
        static let intent = "What the user wants done. question when they ask something rather than ask for an action."
        static let scope = "Which displays, only when the user said."
        static let style = "How to arrange, only when the user said."
        static let app = "The one app whose window to move, only when named."
        static let zone = "Where that window goes, only when said."
        static let desk = "A saved desk, by name, only when named."
        static let apps = "Apps to park or bring back, only when named."
        static let minutes = "Focus length in minutes, only when said."
        static let forbidden = "What was asked that Luna never does."
    }
}
