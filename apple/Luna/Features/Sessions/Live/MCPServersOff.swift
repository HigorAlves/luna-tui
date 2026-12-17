import Foundation

/// Your MCP servers switched off for the sessions Luna runs, per Mac in defaults (`agents.mcpOff.<engine>`, names only):
/// read at each run's start, so a switch applies from the next turn. Your terminal's sessions are untouched. Nothing in
/// the test host.
enum MCPServersOff {
    nonisolated static func key(_ engine: AgentKind) -> String { "agents.mcpOff.\(engine.rawValue)" }

    nonisolated static func read(_ engine: AgentKind, defaults: UserDefaults? = HookServer.isTestHost ? nil : .standard) -> Set<String> {
        Set(defaults?.stringArray(forKey: key(engine)) ?? [])
    }

    nonisolated static func set(_ name: String, off: Bool, _ engine: AgentKind, defaults: UserDefaults? = HookServer.isTestHost ? nil : .standard) {
        guard let defaults else { return }
        var names = read(engine, defaults: defaults)
        if off { names.insert(name) } else { names.remove(name) }
        defaults.set(names.sorted(), forKey: key(engine))
    }
}
