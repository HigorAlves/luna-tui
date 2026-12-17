import Foundation
import LunaCore

/// A request understood by Claude, when the router answers with Claude
/// (chosen, or Auto with Apple Intelligence off and a key set).
///
/// Claude is sent only the words and the names it may use (the apps on screen
/// or parked, the saved desks): never a window's title, frame or text. It answers with one
/// forced call of the `luna_request` tool, whose input is a `LunaRequest`.
/// Not behind `#if !APPSTORE`: the Messages API is open to the sandbox, as the
/// chat's is.
@MainActor
final class ClaudeRequestModel: RequestModel {
    /// Requests that went out, which the test host keeps at zero.
    private(set) var requestsSent = 0
    private let key: () -> String?

    init(service: ClaudeService = .shared, key: (() -> String?)? = nil) {
        self.key = key ?? { service.apiKey }
    }

    func understand(_ utterance: String, vocabulary: RequestVocabulary) async throws -> LunaRequest {
        guard !HookServer.isTestHost else { throw ChatEngineError.noModelInTests }
        guard let key = key(), !key.isEmpty else {
            throw ChatEngineError.failed("Luna Actions need Apple Intelligence or Claude.")
        }
        requestsSent += 1
        let content: [JSONValue]
        do {
            content = try await ClaudeService.post(try JSONEncoder().encode(Self.body(for: utterance, vocabulary: vocabulary)),
                                                   key: key, beta: nil, timeout: 20)
        } catch {
            throw ChatEngineError.failed("Claude couldn't read the request: \(error.localizedDescription)")
        }
        return try Self.request(from: content)
    }

    nonisolated static let toolName = "luna_request"

    /// The request: the utterance as the one user turn, and `luna_request`
    /// forced, its `app`, `apps` and `desk` limited to the vocabulary. The
    /// chat's model, on which a forced tool call is accepted; short, since
    /// the answer is one small tool call.
    nonisolated static func body(for utterance: String, vocabulary: RequestVocabulary) -> JSONValue {
        typealias F = AppleRequestModel.Field
        // Plain strings when there are no names: the planner then finds no such window.
        func choices(_ names: [String], _ description: String? = nil) -> JSONValue {
            var fields: [String: JSONValue] = ["type": "string"]
            if !names.isEmpty { fields["enum"] = .array(names.map(JSONValue.string)) }
            if let description { fields["description"] = .string(description) }
            return .object(fields)
        }
        func oneOf<E: RawRepresentable & CaseIterable>(_: E.Type, _ description: String) -> JSONValue where E.RawValue == String {
            ["type": "string", "enum": .array(E.allCases.map { .string($0.rawValue) }), "description": .string(description)]
        }
        let schema: JSONValue = [
            "type": "object",
            "properties": [
                "intent": oneOf(LunaRequest.Intent.self, F.intent),
                "scope": oneOf(LunaRequest.Scope.self, F.scope),
                "style": oneOf(LunaRequest.Style.self, F.style),
                "app": choices(vocabulary.apps, F.app),
                "zone": oneOf(LunaRequest.Zone.self, F.zone),
                "desk": choices(vocabulary.desks, F.desk),
                "apps": ["type": "array", "items": choices(vocabulary.apps), "description": .string(F.apps)],
                "minutes": ["type": "integer", "description": .string(F.minutes)],
                "forbidden": oneOf(LunaRequest.Forbidden.self, F.forbidden),
            ],
            "required": ["intent"],
        ]
        let tool: JSONValue = [
            "name": .string(toolName),
            "description": .string("Record what the user asked Luna to do."),
            "input_schema": schema,
        ]
        return [
            "model": .string(ClaudeService.model),
            "max_tokens": 300,
            "system": .string(AppleRequestModel.instructions),
            "messages": [["role": "user", "content": [.text(utterance)]]],
            "tools": [tool],
            "tool_choice": ["type": "tool", "name": .string(toolName)],
        ]
    }

    /// The `luna_request` call in a reply, read field by field: a value outside
    /// its enum is left open rather than guessed, as Apple's model would leave
    /// it. A reply with no call is a question for the chat.
    nonisolated static func request(from content: [JSONValue]) throws -> LunaRequest {
        guard let input = content.first(where: { $0["type"]?.string == "tool_use" && $0["name"]?.string == toolName })?["input"]
        else { return LunaRequest(intent: .question) }
        func value<E: RawRepresentable>(_ key: String) -> E? where E.RawValue == String {
            input[key]?.string.flatMap(E.init(rawValue:))
        }
        let apps = input["apps"]?.array?.compactMap(\.string)
        return LunaRequest(intent: value("intent"), scope: value("scope"), style: value("style"),
                           app: input["app"]?.string, zone: value("zone"), desk: input["desk"]?.string,
                           apps: apps?.isEmpty == false ? apps : nil, minutes: input["minutes"]?.int,
                           forbidden: value("forbidden"))
    }
}
