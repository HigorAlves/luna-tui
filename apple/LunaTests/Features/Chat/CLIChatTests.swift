import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign

/// The chat on a CLI's sign-in: one process a turn, the prompt on stdin
/// (never on the command line), nothing of the user's setup loaded, the
/// conversation resumed by the CLI's own id. Shapes from Claude Code 2.1.308
/// and Codex 0.164.0, 2026-10-30.
struct CLIChatTests {

    @Test func claudeRunsBareOfTheUsersSetupWithWebSearchOnly() {
        let args = CLIChat.claudeArguments(system: "You are Mochi.", resume: nil)
        #expect(args.starts(with: ["-p", "--output-format", "json"]))
        #expect(args.contains("--strict-mcp-config") && args.contains("--disable-slash-commands"))
        #expect(args.firstIndex(of: "--tools").map { args[$0 + 1] } == "WebSearch")
        #expect(args.firstIndex(of: "--setting-sources").map { args[$0 + 1] } == "", "no CLAUDE.md, no hooks, no plugins")
        #expect(args.firstIndex(of: "--system-prompt").map { args[$0 + 1] } == "You are Mochi.")
        #expect(!args.contains("--resume"))
        let again = CLIChat.claudeArguments(system: "s", resume: "abc")
        #expect(again.firstIndex(of: "--resume").map { again[$0 + 1] } == "abc")
    }

    @Test func claudesReplyIsItsResultAndSession() throws {
        let out = #"{"type":"result","is_error":false,"result":"pong","session_id":"s-1","usage":{"input_tokens":2,"output_tokens":10,"cache_creation_input_tokens":590,"cache_read_input_tokens":0},"modelUsage":{"claude-sonnet-5-5":{}}}"#
        let reply = try CLIChat.claudeReply(out)
        #expect(reply.text == "pong" && reply.session == "s-1")
        #expect(reply.usage == TokenCount(input: 592, output: 10))
        #expect(reply.model == "claude-sonnet-5-5")
        #expect(throws: ChatEngineError.self) { try CLIChat.claudeReply(#"{"is_error":true,"result":"Not logged in"}"#) }
        #expect(throws: ChatEngineError.self) { try CLIChat.claudeReply("") }
    }

    @Test func codexRunsReadOnlyWithItsInstructionsAndTheImages() {
        let args = CLIChat.codexArguments(instructions: "Be \"Mochi\".", resume: nil, images: ["/tmp/a.png"])
        #expect(args.starts(with: ["exec", "--json", "--skip-git-repo-check"]))
        #expect(args.contains(#"sandbox_mode="read-only""#) && args.contains(#"approval_policy="never""#))
        #expect(args.contains(#"developer_instructions="Be \"Mochi\".""#), "a TOML string")
        #expect(args.firstIndex(of: "-i").map { args[$0 + 1] } == "/tmp/a.png")
        #expect(args.last == "-", "the prompt on stdin")
        let again = CLIChat.codexArguments(instructions: "s", resume: "t-1", images: [])
        #expect(again.starts(with: ["exec", "resume", "t-1", "--json"]))
    }

    @Test func codexsReplyIsItsMessagesThreadAndUsage() throws {
        let out = """
        {"type":"thread.started","thread_id":"t-1"}
        {"type":"turn.started"}
        {"type":"item.completed","item":{"id":"item_0","type":"reasoning","text":"thinking"}}
        {"type":"item.completed","item":{"id":"item_1","type":"agent_message","text":"pong"}}
        {"type":"turn.completed","usage":{"input_tokens":13284,"cached_input_tokens":10880,"output_tokens":5,"reasoning_output_tokens":0}}
        """
        let reply = try CLIChat.codexReply(out)
        #expect(reply.text == "pong" && reply.session == "t-1")
        #expect(reply.usage == TokenCount(input: 13284, output: 5))
        let failed = #"{"type":"turn.failed","error":{"message":"You've hit your usage limit."}}"#
        #expect(throws: ChatEngineError.failed("You've hit your usage limit.")) { try CLIChat.codexReply(failed) }
    }

    /// Text goes in the prompt; an image goes to Codex as a file; a PDF needs an API key.
    @Test func aFileGoesAsTheCLICanTakeIt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let notes = dir.appendingPathComponent("notes.md"), shot = dir.appendingPathComponent("shot.png"), pdf = dir.appendingPathComponent("a.pdf")
        try Data("# Plan".utf8).write(to: notes); try Data([0x89]).write(to: shot); try Data([0x25]).write(to: pdf)

        let text = try CLIChat.prompt("what?", context: .file(name: "notes.md", fileURL: notes), images: true)
        #expect(text.prompt.contains("# Plan") && text.prompt.hasSuffix("what?") && text.images.isEmpty)
        let image = try CLIChat.prompt("what?", context: .file(name: "shot.png", fileURL: shot), images: true)
        #expect(image.images == [shot.path])
        #expect(throws: ChatEngineError.self) { try CLIChat.prompt("what?", context: .file(name: "shot.png", fileURL: shot), images: false) }
        #expect(throws: ChatEngineError.self) { try CLIChat.prompt("what?", context: .file(name: "a.pdf", fileURL: pdf), images: true) }
    }
}

/// Codex on the user's own OpenAI key: the Responses API, nothing stored on
/// OpenAI's side, the conversation sent whole like Claude's.
struct OpenAIServiceTests {
    @Test func aTurnIsTheConversationWithInstructionsAndWebSearch() throws {
        let turns: [JSONValue] = [["role": "user", "content": [["type": "input_text", "text": "hi"]]]]
        let body = try JSONSerialization.jsonObject(with: OpenAIService.body(model: "gpt-5", instructions: "Be Mochi.", turns: turns)) as? [String: Any]
        #expect(body?["model"] as? String == "gpt-5")
        #expect(body?["instructions"] as? String == "Be Mochi.")
        #expect(body?["store"] as? Bool == false)
        #expect((body?["tools"] as? [[String: Any]])?.first?["type"] as? String == "web_search")
        #expect((body?["input"] as? [Any])?.count == 1)
    }

    @Test func theReplyIsItsOutputText() throws {
        let reply = #"{"id":"r","model":"gpt-5-2025","output":[{"type":"web_search_call"},{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Hello"},{"type":"output_text","text":" there."}]}],"usage":{"input_tokens":12,"output_tokens":3}}"#
        let parsed = try OpenAIService.reply(Data(reply.utf8))
        #expect(parsed.text == "Hello there.")
        #expect(parsed.usage == TokenCount(input: 12, output: 3))
        #expect(parsed.model == "gpt-5-2025")
    }

    @Test func filesBecomeInputParts() {
        #expect(OpenAIService.part(for: .image(mediaType: "image/png", base64: "AA=="))["image_url"]?.string == "data:image/png;base64,AA==")
        let pdf = OpenAIService.part(for: .document(base64: "JV=="), name: "a.pdf")
        #expect(pdf["type"]?.string == "input_file" && pdf["file_data"]?.string == "data:application/pdf;base64,JV==")
        #expect(OpenAIService.part(for: .text("x"))["type"]?.string == "input_text")
    }
}
