import Foundation
import LunaCore

/// A model the picker offers. `id` is what the CLI takes.
struct AgentModel: Identifiable, Equatable, Sendable {
    let id: String
    let label: String
    /// The model an alias stands for today ("claude-opus-5-5"), when the CLI says.
    var resolvedModel: String? = nil
    /// The efforts it takes (low … max), as the CLI reports them.
    var efforts: [String] = []
    /// What it is for, one line, in its CLI's words; nil when it gives none.
    var description: String? = nil
}

/// Which agent a session runs. Claude Code and Codex are CLIs riding the
/// user's own sign-in (Claude Code's Keychain item, Codex's
/// ~/.codex/auth.json), or, for a ticket on a · API engine choice
/// (`HarnessChoice`), the user's key handed to that CLI: Luna calls no vendor
/// API for a run. Apple Intelligence has no CLI: Luna's own runner
/// (`AppleAgentTransport`) drives Apple's on-device model with file tools
/// inside the project's folder, and nothing leaves the Mac.
///
/// Decoded leniently where it is kept (`BoardRun`, `BoardTask`): an older Luna
/// reads `apple` as Claude Code, its default, and loses nothing else.
enum AgentKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case claudeCode, codex, apple
    /// OpenCode 2 through its own server (Labs: Session tools): a session in
    /// the window only, offered once it is installed; never a board engine
    /// choice, never on a key of Luna's (`OpenCodeTransport`).
    case opencode

    var id: String { rawValue }

    /// The CLIs a new session can run: Claude Code and Codex, and OpenCode once installed (Labs: Session tools).
    static func offered(opencode: Bool) -> [AgentKind] { clis + (opencode ? [.opencode] : []) }

    /// The CLIs, for the places that start a program or list its models
    /// (the composer's harness switch); Apple's runner is offered as an
    /// engine choice instead (`HarnessChoice.apple`).
    static let clis: [AgentKind] = [.claudeCode, .codex]

    /// A program Luna starts; Apple's runner starts none.
    var hasCLI: Bool { self != .apple }

    var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex:      "Codex"
        case .apple:      "Apple Intelligence"
        case .opencode:   "OpenCode"
        }
    }

    /// Its logo in the asset catalog, from thesvg.org; Apple's mark is drawn
    /// (`HarnessLogo`), an SF Symbol on its tile, so it has none.
    var logo: String {
        switch self {
        case .claudeCode: "Logo-claude"
        case .codex: "Logo-codex"
        case .apple, .opencode: ""
        }
    }

    /// The command the login shell is asked for; none for Apple.
    var tool: String {
        switch self {
        case .claudeCode: "claude"
        case .codex:      "codex"
        case .apple:      ""
        case .opencode:   "opencode"
        }
    }

    /// Tried when the login shell cannot be asked.
    var fallbacks: [String] {
        guard hasCLI else { return [] }
        return ["/opt/homebrew/bin/\(tool)", "/usr/local/bin/\(tool)", NSHomeDirectory() + "/.local/bin/\(tool)"]
    }

    /// Claude Code takes these aliases on `--model` (2.1.287). Codex lists
    /// its models over the protocol, so it has none built in.
    var builtInModels: [AgentModel] {
        switch self {
        case .claudeCode:
            [AgentModel(id: "default", label: "Default"), AgentModel(id: "fable", label: "Fable"),
             AgentModel(id: "opus", label: "Opus"), AgentModel(id: "sonnet", label: "Sonnet"),
             AgentModel(id: "haiku", label: "Haiku")]
        case .codex: []
        case .opencode: [AgentModel(id: "default", label: "OpenCode's default", description: "The model OpenCode's own config picks")]
        case .apple: [AgentModel(id: "default", label: "On this Mac", description: "Apple's on-device model: free, private, lighter")]
        }
    }
}
