import Foundation

/// Codex in a terminal, through its own hooks (Labs: Session tools), pure.
/// Codex 0.171 runs command hooks listed in `$CODEX_HOME/hooks.json`
/// (Claude Code's shape: event → matcher groups → handlers) once the user
/// trusts them in Codex's own review; Luna never writes that trust. Luna's
/// handler runs its bridge (`tools/plugins/luna/codex/luna-codex-hook.js`), which
/// tells `luna.sock` what `HookServer` reads, as `agent: "codex-terminal"`, and
/// holds a PermissionRequest for the notch's click. Luna adds one handler per
/// event and removes only handlers that run its bridge. docs/notch/AGENTS.md §1c.
enum CodexHooks {
    static let agent = "codex-terminal"
    static let scriptName = "luna-codex-hook.js"

    /// What Luna listens to, and each handler's timeout in seconds (Codex
    /// clamps Interrupt to 3). Never PostToolUse: its payload carries the
    /// tool's output, which never leaves Codex. A PermissionRequest waits for
    /// the notch at most 118 s in the bridge, then Codex asks in the terminal.
    static let events: [(name: String, timeout: Int)] = [
        ("SessionStart", 5), ("UserPromptSubmit", 5), ("PreToolUse", 5),
        ("PermissionRequest", 120), ("Stop", 5), ("Interrupt", 3),
    ]

    enum Problem: LocalizedError, Equatable {
        case notHooksJSON
        var errorDescription: String? { "~/.codex/hooks.json isn't a hooks file Luna can read. Nothing was changed." }
    }

    /// The bridge run by Codex: macOS's own JavaScript, nothing to install.
    static func command(script: URL) -> String {
        "/usr/bin/osascript -l JavaScript '" + script.path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    static func isOwn(_ handler: [String: Any]) -> Bool {
        (handler["command"] as? String)?.contains(scriptName) == true
    }

    /// Off the flag, a `codex-terminal` event or request is as if never sent.
    static func heard(_ payload: [String: Any], flag: Bool) -> Bool {
        flag || payload["agent"] as? String != agent
    }

    private static func read(_ data: Data?) throws -> (root: [String: Any], hooks: [String: Any]) {
        guard let data, !data.isEmpty else { return ([:], [:]) }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw Problem.notHooksJSON }
        guard let hooks = root["hooks"] else { return (root, [:]) }
        guard let table = hooks as? [String: Any], table.values.allSatisfy({ $0 is [Any] }) else { throw Problem.notHooksJSON }
        return (root, table)
    }

    private static func write(_ root: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    /// Every group with Luna's handlers taken out; a group or event left empty goes.
    private static func withoutOwn(_ hooks: [String: Any]) -> (hooks: [String: Any], removed: Bool) {
        var out: [String: Any] = [:], removed = false
        for (event, value) in hooks {
            var groups: [Any] = []
            for group in value as? [Any] ?? [] {
                guard var g = group as? [String: Any], let handlers = g["hooks"] as? [[String: Any]] else { groups.append(group); continue }
                let kept = handlers.filter { !isOwn($0) }
                if kept.count != handlers.count { removed = true }
                if kept.isEmpty, !handlers.isEmpty { continue }
                g["hooks"] = kept
                groups.append(g)
            }
            if !groups.isEmpty { out[event] = groups }
        }
        return (out, removed)
    }

    /// The file with Luna's handler on each event (one, the newest command), the rest kept.
    static func install(_ data: Data?, command: String) throws -> Data {
        var (root, hooks) = try read(data)
        hooks = withoutOwn(hooks).hooks
        for (event, timeout) in events {
            var groups = hooks[event] as? [Any] ?? []
            groups.append(["hooks": [["type": "command", "command": command, "timeout": timeout]]])
            hooks[event] = groups
        }
        root["hooks"] = hooks
        return write(root)
    }

    /// The file with Luna's handlers taken out; nil when it has none.
    static func uninstall(_ data: Data) -> Data? {
        guard let file = try? read(data) else { return nil }
        let result = withoutOwn(file.hooks)
        guard result.removed else { return nil }
        var root = file.root
        root["hooks"] = result.hooks
        return write(root)
    }

    /// Nothing left but an empty `hooks`.
    static func isEmpty(_ data: Data) -> Bool {
        guard let file = try? read(data) else { return false }
        return file.hooks.isEmpty && file.root.keys.allSatisfy { $0 == "hooks" }
    }

    /// Every event has Luna's handler with this command.
    static func installed(_ data: Data?, command: String) -> Bool {
        guard let hooks = (try? read(data))?.hooks else { return false }
        return events.allSatisfy { e in
            (hooks[e.name] as? [[String: Any]] ?? []).contains { g in
                (g["hooks"] as? [[String: Any]] ?? []).contains { $0["command"] as? String == command }
            }
        }
    }

    /// Remove, as an edit to show: the file goes only when Luna made it and nothing else is left in it.
    static func removal(file: URL, current: Data, created: Bool) -> ConfigEdit? {
        guard let edited = uninstall(current) else { return nil }
        return ConfigEdit(file: file, original: current, edited: created && isEmpty(edited) ? nil : edited)
    }
}
