import Foundation

/// What an agent asks of you through Luna's MCP (Labs: Session tools,
/// GxAutomation pins 45 and 46), pure: a step only you can do
/// (`needs_you`), its words, its replies. A step is a report, like
/// `task_status`: it never approves, answers or starts anything.
enum SessionAsks {
    /// A step only you can do: sign in somewhere, plug a device in, a call that is yours.
    struct Step: Identifiable, Equatable, Sendable {
        let id: UUID
        /// Luna's session that asked.
        let session: UUID
        /// The agent's own session id, when it has one.
        var agentSessionId: String?
        var title: String
        var why: String
        var since: Date
        /// "Claude Code in Tighten the hook state".
        var who: String
        var project: String?
    }

    /// A key the agent asks for (`secret_request`): its name, never a value.
    struct SecretRequest: Identifiable, Equatable, Sendable {
        let id: UUID
        let session: UUID
        var name: String
        var why: String
        var since: Date
        var who: String
    }

    /// How a step or a request ended for the agent.
    enum Outcome: String, Sendable {
        case done, notNow, stillOpen, closed
    }

    /// Steps one session may have open at once.
    nonisolated static let openAtMost = 3
    /// How long the tool call waits for Done or Not now: under Codex's
    /// `tool_timeout_sec` (360, `CodexFrames`), so the reply always lands.
    nonisolated static let holdFor: Duration = .seconds(300)
    nonisolated static let titleLimit = 120
    nonisolated static let whyLimit = 600

    /// The call's `{title, why}`, trimmed and cut; nil without a title.
    nonisolated static func step(from json: String) -> (title: String, why: String)? {
        guard let args = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else { return nil }
        let title = (args["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let why = (args["why"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        return (String(title.prefix(titleLimit)), String(why.prefix(whyLimit)))
    }

    /// The tool's reply.
    nonisolated static func reply(_ outcome: Outcome, title: String) -> String {
        switch outcome {
        case .done: "The user says it's done: “\(title)”. Carry on."
        case .notNow: "The user put it off: “\(title)”. Don't wait on it: carry on without it, or say what it blocks."
        case .stillOpen: "Not done yet: “\(title)” is still in the user's Needs you. Carry on with what doesn't need it, "
            + "or end your turn; you'll be told when it's done."
        case .closed: "The session closed."
        }
    }

    /// The message a click sends once the call stopped waiting: the user's Done or Not now.
    nonisolated static func later(_ outcome: Outcome, title: String) -> String {
        outcome == .done ? "Done: “\(title)”. Carry on." : "Not now: “\(title)”. Carry on without it."
    }

    nonisolated static let full = "You already have \(openAtMost) steps open for the user. Wait for one to be done before asking for another."
    nonisolated static let noTitle = "A step needs a title: what the user should do, in a few words."
    nonisolated static let notOurs = "Luna doesn't run this session."

    // MARK: - Keys (`secret_request`)

    /// Names Luna or the system already set in a run's environment: never a session's secret.
    nonisolated static let reservedNames: Set<String> = [
        "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "OPENAI_API_KEY", "CODEX_API_KEY", "GH_TOKEN", "GH_ENTERPRISE_TOKEN",
        "GH_HOST", "GITHUB_TOKEN", "PATH", "HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "PWD", "LANG", "TERM", "CI",
        "NODE_OPTIONS", "NODE_PATH", "PYTHONPATH", "SSH_AUTH_SOCK", "CODEX_HOME", "CLAUDECODE", "CLAUDE_PID",
    ]
    /// Families of names that are Luna's, a CLI's or the loader's.
    nonisolated static let reservedPrefixes = ["LUNA_", "ANTHROPIC_", "OPENAI_", "CODEX_", "CLAUDE_", "GH_", "GITHUB_",
                                               "DYLD_", "LD_", "AWS_BEDROCK", "XPC_", "__CF"]

    /// A name a session's secret may have: an environment variable's
    /// (`^[A-Z][A-Z0-9_]{1,63}$`) that is none of Luna's, a CLI's or the system's.
    nonisolated static func secretName(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespaces)
        guard (2...64).contains(name.count), let first = name.unicodeScalars.first, ("A"..."Z").contains(first),
              name.unicodeScalars.allSatisfy({ ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "_" }) else { return nil }
        guard !reservedNames.contains(name), !reservedPrefixes.contains(where: { name.hasPrefix($0) }) else { return nil }
        return name
    }

    /// The tool's reply: given or refused, never the value.
    nonisolated static func secretReply(_ outcome: Outcome, name: String) -> String {
        switch outcome {
        case .done: "The user gave \(name). It is in your environment from your next turn on, never in this conversation: "
            + "end this turn to use it, and never print it."
        case .notNow: "The user refused to give \(name). Carry on without it, or say what it blocks."
        case .stillOpen: "Not given yet: the user hasn't answered for \(name). Carry on without it, or end your turn; you'll be told."
        case .closed: "The session closed."
        }
    }

    /// The message a click sends once the call stopped waiting.
    nonisolated static func secretLater(_ outcome: Outcome, name: String) -> String {
        outcome == .done ? "I gave you \(name): it is in your environment from this turn on. Never print it."
            : "I won't give \(name). Carry on without it."
    }

    nonisolated static let badName = "Not a name Luna gives: use an environment variable's name in capitals (A–Z, 0–9, _), "
        + "none of Luna's, a CLI's or the system's (ANTHROPIC_*, OPENAI_*, GH_*, PATH, HOME…)."
}
