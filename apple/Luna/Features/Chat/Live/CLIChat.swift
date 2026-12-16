import Foundation
import LunaRuntime

/// Tokens one reply took, as its engine counted them: what went in (cached
/// or not) and what came out.
struct TokenCount: Equatable, Codable, Sendable {
    var input: Int
    var output: Int
}

/// The chat on a CLI's own sign-in (Claude Code's, Codex's): one process a
/// turn, the prompt on stdin so it never shows on a command line, nothing of
/// the user's setup loaded (no CLAUDE.md, hooks, plugins, MCP servers or
/// skills), and the conversation resumed by the CLI's own id. Its replies
/// arrive whole. Direct build only: the sandbox cannot start a program.
/// Shapes verified on Claude Code 2.1.308 and Codex 0.164.0, 2026-10-30.
enum CLIChat {
    struct Reply: Equatable {
        var text: String
        /// The CLI's id for the conversation, to resume it next turn.
        var session: String?
        var usage: TokenCount?
        var model: String?
    }

    /// One turn at most this long.
    static let timeout: TimeInterval = 180

    /// An empty folder of Luna's own to run in: no project's instructions are picked up there.
    static var folder: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Luna/Chat", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - Claude Code

    /// `claude -p`, its tools cut to web search, and the user's settings,
    /// MCP servers and skills left out: a chat turn of a few hundred tokens,
    /// not a coding session's eighty thousand.
    static func claudeArguments(system: String, resume: String?) -> [String] {
        ["-p", "--output-format", "json",
         "--tools", "WebSearch", "--allowedTools", "WebSearch",
         "--strict-mcp-config", "--disable-slash-commands", "--setting-sources", "",
         "--settings", #"{"enabledPlugins":{"luna@luna":false}}"#,
         "--model", "sonnet", "--system-prompt", system]
            + (resume.map { ["--resume", $0] } ?? [])
    }

    static func claudeReply(_ stdout: String) throws -> Reply {
        guard let object = try? JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any] else {
            throw ChatEngineError.failed("Claude Code's reply could not be read.")
        }
        let text = (object["result"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if object["is_error"] as? Bool == true { throw ChatEngineError.failed(text.isEmpty ? "Claude Code couldn't answer." : text) }
        let usage = (object["usage"] as? [String: Any]).map { u in
            TokenCount(input: ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"].reduce(0) { $0 + ((u[$1] as? Int) ?? 0) },
                       output: u["output_tokens"] as? Int ?? 0)
        }
        return Reply(text: text, session: object["session_id"] as? String, usage: usage,
                     model: (object["modelUsage"] as? [String: Any])?.keys.sorted().first)
    }

    // MARK: - Codex

    /// `codex exec` (or `exec resume`), read-only and never asking, Luna's
    /// instructions as the developer's, the prompt on stdin.
    static func codexArguments(instructions: String, resume: String?, images: [String]) -> [String] {
        ["exec"] + (resume.map { ["resume", $0] } ?? [])
            + ["--json", "--skip-git-repo-check",
               "-c", #"sandbox_mode="read-only""#, "-c", #"approval_policy="never""#,
               "-c", "developer_instructions=\(tomlString(instructions))"]
            + images.flatMap { ["-i", $0] }
            + ["-"]
    }

    /// A TOML basic string: quoted, with `\` and `"` and control characters escaped.
    static func tomlString(_ s: String) -> String {
        var out = "\""
        for c in s.unicodeScalars {
            switch c {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where c.value < 0x20: out += String(format: "\\u%04X", c.value)
            default: out.unicodeScalars.append(c)
            }
        }
        return out + "\""
    }

    static func codexReply(_ stdout: String) throws -> Reply {
        var reply = Reply(text: "")
        var messages: [String] = []
        for line in stdout.split(separator: "\n") {
            guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            switch event["type"] as? String {
            case "thread.started":
                reply.session = event["thread_id"] as? String
            case "item.completed":
                if let item = event["item"] as? [String: Any], item["type"] as? String == "agent_message",
                   let text = item["text"] as? String { messages.append(text) }
            case "turn.completed":
                if let u = event["usage"] as? [String: Any] {
                    reply.usage = TokenCount(input: u["input_tokens"] as? Int ?? 0, output: u["output_tokens"] as? Int ?? 0)
                }
            case "turn.failed", "error":
                let message = ((event["error"] as? [String: Any])?["message"] ?? event["message"]) as? String
                throw ChatEngineError.failed(message ?? "Codex couldn't answer.")
            default:
                continue
            }
        }
        reply.text = messages.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.text.isEmpty else { throw ChatEngineError.failed("Codex's reply was empty.") }
        return reply
    }

    // MARK: - The prompt

    /// The turn's prompt, the window or file in view folded in as text (as
    /// Apple's engines take it), and the images to hand Codex as files. A
    /// PDF, or an image for a CLI that takes none, needs an API key.
    static func prompt(_ query: String, context: PromptContext?, images: Bool) throws -> (prompt: String, images: [String]) {
        guard case let .file(name, url?) = context else {
            return (AppleChatEngine.prompt(query: query, context: context, fileText: nil, budget: AttachmentBlock.maxTextBytes), [])
        }
        let ext = url.pathExtension.lowercased()
        if ["png", "jpg", "jpeg", "gif", "webp"].contains(ext) {
            guard images else { throw ChatEngineError.failed("On your subscription Claude reads text files for now. An API key reads images and PDFs.") }
            return ("File: \(name)\n\n\(query)", [url.path])
        }
        guard let data = try? Data(contentsOf: url), case .text(let text)? = AttachmentBlock(named: url, data: data) else {
            throw ChatEngineError.failed("On your subscription this file can't be read here. An API key reads PDFs and images.")
        }
        let body = text.hasPrefix("File contents:\n") ? String(text.dropFirst("File contents:\n".count)) : text
        return (AppleChatEngine.prompt(query: query, context: context, fileText: body, budget: AttachmentBlock.maxTextBytes), [])
    }

    // MARK: - Running

    /// Runs the CLI for one turn. Never from the test host.
    static func run(_ kind: AgentKind, _ arguments: [String], input: String) async throws -> String {
        guard !HookServer.isTestHost else { throw ChatEngineError.noModelInTests }
        #if APPSTORE
        throw ChatEngineError.failed("Chatting on your subscription needs Luna's direct build.")
        #else
        let found = await LoginShell.locate(kind.tool, fallbacks: kind.fallbacks)
        guard let url = found.url else { throw ChatEngineError.failed("\(kind == .codex ? "Codex" : "Claude Code") isn't installed.") }
        guard let out = await LoginShell.run(url, arguments, path: found.path, timeout: timeout,
                                             environment: ["CLAUDECODE": "", "CLAUDE_CODE_ENTRYPOINT": ""],
                                             cwd: folder, input: Data(input.utf8)) else {
            throw ChatEngineError.failed("\(kind == .codex ? "Codex" : "Claude Code") couldn't start.")
        }
        // Claude says why in its JSON, Codex in its events, even when they exit non-zero.
        guard out.exitCode == 0 || !out.stdout.isEmpty else {
            let why = out.stderr.split(separator: "\n").last.map(String.init) ?? "exit \(out.exitCode)"
            throw ChatEngineError.failed(why)
        }
        return out.stdout
        #endif
    }
}
