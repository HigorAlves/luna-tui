import Foundation
import LunaNetworking
import LunaCore

/// Codex as the chat's engine on the user's own OpenAI key: the Responses
/// API with web search. Nothing is stored on OpenAI's side (`store: false`);
/// the conversation is sent whole each turn, as Claude's is.
@MainActor
final class OpenAIService {
    static let shared = OpenAIService()

    private let keychain: KeychainStore
    private let tracker: UsageTracker

    init(keychain: KeychainStore = .shared, tracker: UsageTracker = .shared) {
        self.keychain = keychain
        self.tracker = tracker
    }

    var apiKey: String? { keychain.get(AssistantProvider.codex.keyItem) }

    private var turns: [JSONValue] = []
    private let attachments = ChatAttachmentCache()
    private var contexts = ChatContextLedger()

    func clearConversation() {
        turns = []
        contexts.reset()
        attachments.reset()
    }

    /// Codex's answer to `query`, the conversation kept for the next one.
    func reply(to query: String, context: PromptContext?, persona: ChatPersona, model: String) async throws -> (text: String, usage: TokenCount?) {
        guard !HookServer.isTestHost else { throw ChatEngineError.noModelInTests }
        guard let key = apiKey, !key.isEmpty else {
            throw ChatEngineError.failed("Codex needs an OpenAI API key. Add it in Settings → Assistant.")
        }
        var content: [JSONValue] = []
        if let context = contexts.take(context) { content += await parts(for: context) }
        content.append(["type": "input_text", "text": .string(query)])
        turns.append(["role": "user", "content": .array(content)])

        let reply: Reply
        do {
            let body = try Self.body(model: model, instructions: ClaudeService.systemPrompt(buddy: persona.buddy, userName: persona.userName),
                                     turns: turns)
            reply = try Self.reply(try await Self.post(body, key: key))
        } catch {
            turns.removeLast()
            contexts.undo()
            throw ChatEngineError.failed("No reply: \(error.localizedDescription)")
        }
        if let usage = reply.usage {
            tracker.record(model: reply.model ?? model, counts: TokenCounts(input: usage.input, output: usage.output))
        }
        turns.append(["role": "assistant", "content": [["type": "output_text", "text": .string(reply.text)]]])
        guard !reply.text.isEmpty else { throw ChatEngineError.failed("The reply was empty.") }
        return (reply.text, reply.usage)
    }

    private func parts(for context: PromptContext) async -> [JSONValue] {
        switch context {
        case let .window(app, title, url, text):
            return ClaudeService.windowBlocks(app: app, title: title, url: url, text: text).compactMap { $0["text"]?.string }
                .map { ["type": "input_text", "text": .string($0)] }
        case let .file(name, url):
            var file: [JSONValue] = []
            if let url, let block = await attachments.block(for: url) { file.append(Self.part(for: block, name: name)) }
            return file + [["type": "input_text", "text": .string("File: \(name)")]]
        }
    }

    // MARK: - The wire

    /// A file as a Responses input part.
    nonisolated static func part(for block: AttachmentBlock, name: String = "file") -> JSONValue {
        switch block {
        case .image(let mediaType, let base64):
            ["type": "input_image", "image_url": .string("data:\(mediaType);base64,\(base64)")]
        case .document(let base64):
            ["type": "input_file", "filename": .string(name), "file_data": .string("data:application/pdf;base64,\(base64)")]
        case .text(let text):
            ["type": "input_text", "text": .string(text)]
        }
    }

    nonisolated static func body(model: String, instructions: String, turns: [JSONValue]) throws -> Data {
        let body: JSONValue = ["model": .string(model), "instructions": .string(instructions), "input": .array(turns),
                               "tools": [["type": "web_search"]], "store": false, "max_output_tokens": 4096]
        return try JSONEncoder().encode(body)
    }

    struct Reply: Equatable {
        var text: String
        var usage: TokenCount?
        var model: String?
    }

    /// Every `output_text` of every message in the output, in order.
    nonisolated static func reply(_ data: Data) throws -> Reply {
        guard let object = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw ChatEngineError.failed("The reply could not be read.") }
        let text = (object["output"]?.array ?? []).filter { $0["type"]?.string == "message" }
            .flatMap { $0["content"]?.array ?? [] }
            .compactMap { $0["type"]?.string == "output_text" ? $0["text"]?.string : nil }
            .joined()
        let usage = object["usage"].map { TokenCount(input: $0["input_tokens"]?.int ?? 0, output: $0["output_tokens"]?.int ?? 0) }
        return Reply(text: text.trimmingCharacters(in: .whitespacesAndNewlines), usage: usage, model: object["model"]?.string)
    }

    /// Ephemeral: the key and the conversation are kept by no cookie jar or disk cache.
    nonisolated private static let transport = URLSessionTransport()

    /// `POST /v1/responses` with the user's key. Never called from the test host.
    nonisolated static func post(_ body: Data, key: String, timeout: TimeInterval = 60) async throws -> Data {
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.addValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.addValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = body
        let (reply, response) = try await transport.send(request)
        guard response.statusCode == 200 else {
            // OpenAI's own explanation is the most useful thing to show.
            let message = (try? JSONDecoder().decode(JSONValue.self, from: reply))?["error"]?["message"]?.string
            throw ChatEngineError.failed(message ?? String(data: reply, encoding: .utf8) ?? "unknown error")
        }
        return reply
    }
}
