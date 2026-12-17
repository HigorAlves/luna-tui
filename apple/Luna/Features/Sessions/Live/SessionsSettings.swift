import Foundation

/// Settings → AI Tools → Sessions, as values. Each is one UserDefaults key
/// (`agents.…`, the ones the pane has always used: never rename one), read
/// where the thing it tunes happens, and every read is made safe here, so a
/// stale or hand-edited value falls back to what Luna did before the setting
/// existed. The test host reads nothing (its defaults are the user's own).
enum SessionsSettings {
    /// The defaults a read uses: the user's, or none in the test host.
    nonisolated static var live: UserDefaults? { HookServer.isTestHost ? nil : .standard }

    // MARK: - New sessions

    /// A session never starts on these: full access is a choice made for one session.
    nonisolated static let neverDefault: Set<String> = ["bypassPermissions", "full-access"]

    nonisolated static func modeKey(_ kind: AgentKind) -> String { "agents.default.mode.\(kind.rawValue)" }
    nonisolated static func modelKey(_ kind: AgentKind) -> String { "agents.default.model.\(kind.rawValue)" }
    nonisolated static func effortKey(_ kind: AgentKind) -> String { "agents.default.effort.\(kind.rawValue)" }

    /// The modes a default may be: every mode the engine has but full access.
    nonisolated static func defaultableModes(_ kind: AgentKind) -> [(id: String, label: String, detail: String)] {
        AgentComposer.modes(kind).filter { !neverDefault.contains($0.id) }
    }

    /// The mode a new session of `kind` starts in; the engine's own start when unset or no longer offered.
    nonisolated static func defaultMode(_ kind: AgentKind, in defaults: UserDefaults? = live) -> String {
        guard let saved = defaults?.string(forKey: modeKey(kind)),
              defaultableModes(kind).contains(where: { $0.id == saved }) else { return AgentSession.defaultMode(kind) }
        return saved
    }

    /// The model a new session starts on; nil is the engine's own default.
    nonisolated static func defaultModel(_ kind: AgentKind, in defaults: UserDefaults? = live) -> String? {
        guard let saved = defaults?.string(forKey: modelKey(kind)), saved != "default",
              kind.builtInModels.contains(where: { $0.id == saved }) else { return nil }
        return saved
    }

    /// The effort a new session starts at; nil is the model's usual depth.
    nonisolated static func defaultEffort(_ kind: AgentKind, in defaults: UserDefaults? = live) -> String? {
        guard let saved = defaults?.string(forKey: effortKey(kind)), saved != "default",
              AgentComposer.efforts(kind).contains(where: { $0.id == saved }) else { return nil }
        return saved
    }

    // MARK: - Warm spares

    nonisolated static let warmLimitKey = "agents.warmSpares.limit"
    nonisolated static let warmMinutesKey = "agents.warmSpares.minutes"
    nonisolated static let warmLimits = 1...2
    nonisolated static let warmMinuteChoices = [5, 10, 20, 30]

    /// How many next-turn processes wait at once: two unless chosen.
    nonisolated static func warmLimit(in defaults: UserDefaults? = live) -> Int {
        let saved = defaults?.object(forKey: warmLimitKey) as? Int ?? 2
        return min(max(saved, warmLimits.lowerBound), warmLimits.upperBound)
    }

    /// How long a spare waits for its turn: ten minutes unless chosen.
    nonisolated static func warmIdle(in defaults: UserDefaults? = live) -> Duration {
        let saved = defaults?.object(forKey: warmMinutesKey) as? Int ?? 10
        let minutes = warmMinuteChoices.contains(saved) ? saved : 10
        return .seconds(minutes * 60)
    }

    // MARK: - History and names

    nonisolated static let rowsKey = "agents.history.rows"
    nonisolated static let rowChoices = [100, 200, 500, 1000]

    /// How many rows a session keeps (`AgentSession.maxMessages`): two hundred unless chosen.
    nonisolated static func rowsKept(in defaults: UserDefaults? = live) -> Int {
        let saved = defaults?.object(forKey: rowsKey) as? Int ?? 200
        return rowChoices.contains(saved) ? saved : 200
    }

    nonisolated static let previousKeepKey = "agents.previous.keepDays"
    /// Settings' choices; 0 is forever.
    nonisolated static let previousKeepChoices = [7, 30, 90, 0]

    /// How many days a closed session stays in Previous (Labs: Session
    /// tools): thirty unless chosen; nil keeps it until it is deleted.
    nonisolated static func previousKeepDays(in defaults: UserDefaults? = live) -> Int? {
        let saved = defaults?.object(forKey: previousKeepKey) as? Int ?? 30
        guard previousKeepChoices.contains(saved) else { return 30 }
        return saved == 0 ? nil : saved
    }

    nonisolated static let closeEmptyKey = "agents.closeEmptySessions"

    /// A new session in a folder closes that folder's empty ones to Previous
    /// (Labs: Session tools). Off unless turned on.
    nonisolated static func closesEmptySessions(in defaults: UserDefaults? = live) -> Bool {
        defaults?.object(forKey: closeEmptyKey) as? Bool ?? false
    }

    nonisolated static let transcriptNamesKey = "agents.names.writeTranscript"

    /// Whether a rename of a Luna-run Claude Code session is also written to
    /// its transcript (the line `/rename` writes). On unless turned off.
    nonisolated static func writesTranscriptNames(in defaults: UserDefaults? = live) -> Bool {
        defaults?.object(forKey: transcriptNamesKey) as? Bool ?? true
    }

    // MARK: - Terminal

    nonisolated static let terminalKey = "agents.terminal.preferred"

    /// The terminal "Open terminal" raises first when the session's own is
    /// not running; nil is automatic (the first known one that runs).
    nonisolated static func preferredTerminal(in defaults: UserDefaults? = live) -> String? {
        guard let saved = defaults?.string(forKey: terminalKey), TerminalOpener.known.contains(saved) else { return nil }
        return saved
    }
}
