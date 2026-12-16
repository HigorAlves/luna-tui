import Foundation

/// The terminal view inside Luna (Labs: Session tools, direct build), pure:
/// when a session may be opened in it, what runs there (`claude --resume` or
/// `codex resume`, the agent's own TUI on the CLI's own sign-in), its
/// environment, the keys typed, and the transcript's tail read back into the
/// thread when it closes. While it is open the session's composer refuses
/// ("Close the terminal view first"): one writer to the conversation at a time.
enum TerminalSession {
    static let closeFirst = "Close the terminal view first"

    /// Why the terminal can't open on it now; nil when it can.
    static func refusal(_ s: AgentSession) -> String? {
        if s.kind == .apple { return "Apple Intelligence has no terminal of its own." }
        if s.agentSessionId == nil { return "Send it a first message: then its terminal can resume it." }
        if s.isBusy || !s.queue.isEmpty { return "Wait for the turn to end, or stop it." }
        if s.billing != .subscription { return "A session on an API key resumes in Luna only." }
        return nil
    }

    /// What runs on the PTY: the CLI's name and its arguments.
    static func command(_ s: AgentSession) -> (tool: String, arguments: [String])? {
        guard let id = s.agentSessionId else { return nil }
        switch s.kind {
        case .claudeCode: return ("claude", ["--resume", id])
        case .codex: return ("codex", ["resume", id])
        default: return nil
        }
    }

    /// Luna's own environment as a terminal would have it, on the CLI's own
    /// sign-in: every key variable taken out, as for a subscription run.
    static func environment(base: [String: String], path: String?, kind: AgentKind) -> [String: String] {
        var env = MachineTokens.withoutToken(base)
        if let path { env["PATH"] = path }
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        for key in ["CI", "CLAUDECODE", "CLAUDE_CODE_SESSION_ID", "CLAUDE_CODE_CHILD_SESSION", "CLAUDE_CODE_ENTRYPOINT",
                    "CLAUDE_CODE_SSE_PORT", "CLAUDE_PID", "XCTestConfigurationFilePath"] { env[key] = nil }
        for (key, value) in HarnessCredentials.overrides(kind: kind, billing: .subscription, key: nil) {
            env[key] = value.isEmpty ? nil : value
        }
        return env
    }

    // MARK: - Keys

    /// A key typed in the view, as a terminal sends it. `control` for ⌃.
    static func bytes(keyCode: UInt16, characters: String?, control: Bool) -> Data? {
        switch keyCode {
        case 36, 76: return Data([0x0D])
        case 51: return Data([0x7F])
        case 48: return Data([0x09])
        case 53: return Data([0x1B])
        case 123: return Data("\u{1B}[D".utf8)
        case 124: return Data("\u{1B}[C".utf8)
        case 125: return Data("\u{1B}[B".utf8)
        case 126: return Data("\u{1B}[A".utf8)
        case 117: return Data("\u{1B}[3~".utf8)
        case 115: return Data("\u{1B}[H".utf8)
        case 119: return Data("\u{1B}[F".utf8)
        case 116: return Data("\u{1B}[5~".utf8)
        case 121: return Data("\u{1B}[6~".utf8)
        default: break
        }
        guard let characters, !characters.isEmpty else { return nil }
        if control, let scalar = characters.lowercased().unicodeScalars.first, scalar.isASCII,
           (0x61...0x7A).contains(scalar.value) || "@[\\]^_".unicodeScalars.contains(scalar) {
            return Data([UInt8(scalar.value) & 0x1F])
        }
        return Data(characters.utf8)
    }

    // MARK: - The tail

    /// Claude Code's transcript lines written while the terminal was open: its prompts and replies.
    static func tail(claude text: String) -> [AgentMessage] {
        text.split(separator: "\n").compactMap { ConversationReader.parse(String($0)) }.compactMap { m in
            let words = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty, !(m.role == .user && words.hasPrefix("<")) else { return nil }
            return AgentMessage(role: m.role == .user ? .user : .assistant, text: words)
        }
    }

    /// Codex's rollout lines written while it was open: its `event_msg`
    /// user and agent messages (not verified live; docs/notch/AGENTS.md).
    static func tail(codex text: String) -> [AgentMessage] {
        text.split(separator: "\n").compactMap { raw -> AgentMessage? in
            guard let line = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any],
                  line["type"] as? String == "event_msg", let payload = line["payload"] as? [String: Any],
                  let words = (payload["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty
            else { return nil }
            switch payload["type"] as? String {
            case "user_message": return AgentMessage(role: .user, text: words)
            case "agent_message": return AgentMessage(role: .assistant, text: words)
            default: return nil
            }
        }
    }
}
