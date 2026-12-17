import Foundation
import LunaNetworking
import LunaCore
import BuddyEngine

// MARK: - What goes with a message

/// The chat's context bookkeeping: what has been sent, and the one step to
/// undo when a send fails.
struct ChatContextLedger {
    private(set) var sent: PromptContext?
    private var before: PromptContext?

    /// The context to send now, or nil when it already went (or there is none).
    mutating func take(_ context: PromptContext?) -> PromptContext? {
        guard ClaudeService.shouldSend(context: context, lastSent: sent) else { return nil }
        before = sent
        sent = context
        return context
    }

    /// The last send failed: its context has not gone after all.
    mutating func undo() { sent = before }

    mutating func reset() { sent = nil; before = nil }
}

/// A file attached to the chat, as the content block the API takes.
enum AttachmentBlock: Equatable, Sendable {
    case document(base64: String)
    case image(mediaType: String, base64: String)
    case text(String)

    /// Text and code go inline, up to this many bytes.
    static let maxTextBytes = 200_000

    init?(named url: URL, data: Data) {
        switch url.pathExtension.lowercased() {
        case "pdf":         self = .document(base64: data.base64EncodedString())
        case "jpg", "jpeg": self = .image(mediaType: "image/jpeg", base64: data.base64EncodedString())
        case "png":         self = .image(mediaType: "image/png", base64: data.base64EncodedString())
        case "gif":         self = .image(mediaType: "image/gif", base64: data.base64EncodedString())
        case "webp":        self = .image(mediaType: "image/webp", base64: data.base64EncodedString())
        default:
            guard data.count <= Self.maxTextBytes, let text = String(data: data, encoding: .utf8) else { return nil }
            self = .text("File contents:\n\(text)")
        }
    }

    /// The content block, as the Messages API takes it.
    var json: JSONValue {
        switch self {
        case .document(let base64):
            ["type": "document", "source": ["type": "base64", "media_type": "application/pdf", "data": .string(base64)]]
        case .image(let mediaType, let base64):
            ["type": "image", "source": ["type": "base64", "media_type": .string(mediaType), "data": .string(base64)]]
        case .text(let text):
            .text(text)
        }
    }
}

/// The chat's attachment, read and encoded once.
///
/// The ledger already keeps a file from being sent twice in a row, but a send
/// that failed is retried, and a file can come back after a window was
/// attached in between: each read the file again and base64-encoded it again,
/// megabytes at a time, on the main actor. It holds one file, so another
/// replaces it, and a new chat drops it. The file is known by its date and
/// size as well as its path: a file dropped again lands on the same inbox
/// path, and an edited one must not be answered with the old bytes.
@MainActor
final class ChatAttachmentCache {
    typealias Reader = @Sendable (URL) -> Data?

    private struct Held: Sendable {
        let url: URL
        let modified: Date?
        let size: Int?
        let block: AttachmentBlock
    }

    private let read: Reader
    private var held: Held?

    init(read: @escaping Reader = { try? Data(contentsOf: $0) }) {
        self.read = read
    }

    /// The block for `url`, or nil when it cannot be read or is not something
    /// the API takes. The disk is touched off the main actor.
    func block(for url: URL) async -> AttachmentBlock? {
        let read = self.read
        let held = self.held
        let fresh = await Task.detached(priority: .userInitiated) { () -> Held? in
            // Asked of the file system each time: a URL remembers the
            // resource values it was first asked for.
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let modified = attributes?[.modificationDate] as? Date
            let size = (attributes?[.size] as? NSNumber)?.intValue
            if let held, held.url == url, held.modified == modified, held.size == size { return held }
            guard let data = read(url), let block = AttachmentBlock(named: url, data: data) else { return nil }
            return Held(url: url, modified: modified, size: size, block: block)
        }.value
        self.held = fresh
        return fresh?.block
    }

    func reset() { held = nil }
}

/// Claude as the chat's engine, through the Anthropic Messages API with web
/// search. Separate from Claude Code: it uses the user's own API key.
@MainActor
final class ClaudeService {
    static let shared = ClaudeService()

    private let keychain: KeychainStore
    private let tracker: UsageTracker

    init(keychain: KeychainStore = .shared, tracker: UsageTracker = .shared) {
        self.keychain = keychain
        self.tracker = tracker
    }

    var apiKey: String? { keychain.get("anthropic-api-key") }

    /// The conversation as the API keeps it, sent whole with every message:
    /// the user's turns as Luna wrote them, Claude's as they came back.
    private var turns: [Turn] = []
    private let attachments = ChatAttachmentCache()
    /// Which context has gone out, so a new one (a file dropped later) is sent
    /// too, an unchanged one is not repeated, and a failed send is retried.
    private var contexts = ChatContextLedger()

    func clearConversation() {
        turns = []
        contexts.reset()
        attachments.reset()
    }

    nonisolated static func shouldSend(context: PromptContext?, lastSent: PromptContext?) -> Bool {
        guard let context else { return false }
        return context != lastSent
    }

    /// Who answers: the buddy the user chose, speaking to them by name.
    static func systemPrompt(buddy: BuddyID, userName: String) -> String {
        let whose = userName.isEmpty ? "the Mac of the person using it" : "\(userName)'s Mac"
        return """
        You are \(buddy.displayName), a small companion who lives in the notch of \(whose). \
        You have web search access and can help with anything: research, coding, places, recommendations, tasks, questions. \
        Respond in the user's language. Be as thorough as the task needs. \
        No markdown formatting (no **, no ##, no bullet dashes). Use plain text with line breaks.
        """
    }

    // MARK: - A message

    /// Claude's answer to `query`, the conversation kept for the next one.
    func reply(to query: String, context: PromptContext?, persona: ChatPersona) async throws -> String {
        guard !HookServer.isTestHost else { throw ChatEngineError.noModelInTests }
        guard let key = apiKey, !key.isEmpty else {
            throw ChatEngineError.failed("Chat needs an Anthropic API key. Add it in Settings → Assistant.")
        }
        var content: [JSONValue] = []
        if let context = contexts.take(context) { content += await blocks(for: context) }
        content.append(.text(query))
        turns.append(Turn(role: "user", content: content))

        let reply: [JSONValue]
        do {
            reply = try await send(key: key, persona: persona)
        } catch {
            // The question goes back unasked, so the next one is not two user turns in a row.
            turns.removeLast()
            contexts.undo()
            throw ChatEngineError.failed(error is UnreadableReply ? "The reply could not be read." : "No reply: \(error.localizedDescription)")
        }
        // Kept whole, search results and all, for the turns that follow.
        turns.append(Turn(role: "assistant", content: reply))
        let answer = Self.answerText(from: reply)
        guard !answer.isEmpty else { throw ChatEngineError.failed("The reply was empty.") }
        return answer
    }

    private func blocks(for context: PromptContext) async -> [JSONValue] {
        switch context {
        case let .window(app, title, url, text):
            return Self.windowBlocks(app: app, title: title, url: url, text: text)
        case let .file(name, url):
            var file: [JSONValue] = []
            if let url, let block = await attachments.block(for: url) { file.append(block.json) }
            return file + [.text("File: \(name)")]
        }
    }

    /// A window as content blocks: its title line, then its text when the user
    /// asked Luna to read it, inline up to the size a text file may be.
    nonisolated static func windowBlocks(app: String, title: String, url: String?, text: WindowText?) -> [JSONValue] {
        let line = JSONValue.text("Context — App: \(app), Window: \(title)" + (url.map { ", URL: \($0)" } ?? ""))
        guard let text else { return [line] }
        var body = text.text, cut = text.cut
        if body.utf8.count > AttachmentBlock.maxTextBytes {
            // Cut on a character, never inside one: the prefix of its UTF-8 that is whole.
            body = String(decoding: body.utf8.prefix(AttachmentBlock.maxTextBytes), as: UTF8.self)
            if body.last == "\u{FFFD}" { body.removeLast() }
            cut = true
        }
        let note = cut ? "\n" + ContextBudget.cutNote : ""
        return [line, .text("\(AppleChatEngine.heading(for: text)):\n\(body)\(note)")]
    }

    /// Claude's answer: every text block. Text that runs on (a sentence cut
    /// around its citations) is joined as it is; text after a search starts
    /// a new paragraph.
    nonisolated static func answerText(from content: [JSONValue]) -> String {
        var answer = "", afterOther = false
        for block in content {
            guard block["type"]?.string == "text", let text = block["text"]?.string else {
                afterOther = true
                continue
            }
            if afterOther && !answer.isEmpty { answer = answer.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" }
            answer += text
            afterOther = false
        }
        return answer.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - The request

    private func send(key: String, persona: ChatPersona) async throws -> [JSONValue] {
        let body = Request(system: Self.systemPrompt(buddy: persona.buddy, userName: persona.userName), messages: turns)
        return try await Self.post(try JSONEncoder().encode(body), key: key, beta: "web-search-2025-03-05", tracker: tracker)
    }

    /// The model the chat answers with, and the one that reads a Luna Action
    /// when the router picks Claude: one model the user's key is used for.
    nonisolated static let model = "claude-sonnet-4-6"

    /// Ephemeral: the key and the conversation are kept by no cookie jar or disk cache.
    nonisolated private static let transport = URLSessionTransport()

    /// `POST /v1/messages` with the user's key: the reply's content blocks.
    /// The chat's turns and `ClaudeRequestModel`'s one forced tool call both
    /// go out this way. Never called from the test host (its callers check).
    nonisolated static func post(_ body: Data, key: String, beta: String?, timeout: TimeInterval = 45,
                                  tracker: UsageTracker = .shared) async throws -> [JSONValue] {
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.addValue(key, forHTTPHeaderField: "x-api-key")
        request.addValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        if let beta { request.addValue(beta, forHTTPHeaderField: "anthropic-beta") }
        request.addValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = body

        let (reply, response) = try await Self.transport.send(request)
        guard response.statusCode == 200 else {
            // The API's own explanation is the most useful thing to show.
            throw Refused(explanation: String(data: reply, encoding: .utf8) ?? "unknown error")
        }
        guard let decoded = try? JSONDecoder().decode(Reply.self, from: reply) else { throw UnreadableReply() }
        if let usage = decoded.usage {
            tracker.record(model: decoded.model ?? model, counts: usage.counts)
        }
        return decoded.content
    }

    struct Turn: Encodable {
        let role: String
        let content: [JSONValue]
    }

    /// `POST /v1/messages`, with the server's web search tool.
    private struct Request: Encodable {
        let model = ClaudeService.model
        let maxTokens = 4096
        let tools = [WebSearch()]
        let system: String
        let messages: [Turn]

        struct WebSearch: Encodable {
            let type = "web_search_20250305"
            let name = "web_search"
            let maxUses = 5
            enum CodingKeys: String, CodingKey { case type, name, maxUses = "max_uses" }
        }

        enum CodingKeys: String, CodingKey { case model, maxTokens = "max_tokens", tools, system, messages }
    }

    private struct Reply: Decodable {
        let content: [JSONValue]
        let model: String?
        let usage: Usage?

        /// What the reply took, counted in Usage as the chat's own (a key's spend).
        struct Usage: Decodable {
            let input_tokens: Int?
            let output_tokens: Int?
            let cache_creation_input_tokens: Int?
            let cache_read_input_tokens: Int?

            var counts: TokenCounts {
                TokenCounts(input: input_tokens ?? 0, output: output_tokens ?? 0,
                            cacheWrite5m: cache_creation_input_tokens ?? 0, cacheRead: cache_read_input_tokens ?? 0)
            }
        }
    }

    private struct Refused: LocalizedError {
        let explanation: String
        var errorDescription: String? { explanation }
    }

    private struct UnreadableReply: Error {}
}
