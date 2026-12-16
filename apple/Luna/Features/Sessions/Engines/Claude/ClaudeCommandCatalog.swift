import Foundation

/// Claude Code's slash commands and skills, read from where it keeps them,
/// so the palette can list them with their descriptions before a session
/// reports its own list, and for sessions seen only through the mod.
///
/// `~/.claude/commands/<name>.md`, `~/.claude/skills/<name>/SKILL.md`, and
/// each plugin's `commands/` and `skills/` under the plugin cache
/// (`<marketplace>/<plugin>/<version>/`, newest version), named `plugin:name`.
/// A project adds `<cwd>/.claude/commands` and `.claude/skills`.
enum ClaudeCommandCatalog {
    /// The few built-in commands worth typing from a composer.
    nonisolated static let builtIns: [AgentCommand] = [
        AgentCommand(name: "compact", description: "Compact the context, keeping a summary", isSkill: false),
        AgentCommand(name: "clear", description: "Start the conversation over", isSkill: false),
        AgentCommand(name: "model", description: "Switch the model for this session", isSkill: false),
        AgentCommand(name: "effort", description: "Set the effort level: low, medium, high, xhigh, max", isSkill: false),
        AgentCommand(name: "context", description: "Show what fills the context window", isSkill: false),
    ]

    nonisolated static func scan(home: URL = URL(fileURLWithPath: NSHomeDirectory()), project: URL? = nil) -> [AgentCommand] {
        var found: [String: AgentCommand] = [:]
        func add(_ c: AgentCommand) { found[c.name] = c }
        let claude = home.appendingPathComponent(".claude")
        for c in commands(in: claude.appendingPathComponent("commands"), prefix: "") { add(c) }
        for c in skills(in: claude.appendingPathComponent("skills"), prefix: "") { add(c) }
        for plugin in newestPlugins(in: claude.appendingPathComponent("plugins/cache")) {
            for c in commands(in: plugin.url.appendingPathComponent("commands"), prefix: plugin.name + ":") { add(c) }
            for c in skills(in: plugin.url.appendingPathComponent("skills"), prefix: plugin.name + ":") { add(c) }
        }
        if let project {
            for c in commands(in: project.appendingPathComponent(".claude/commands"), prefix: "") { add(c) }
            for c in skills(in: project.appendingPathComponent(".claude/skills"), prefix: "") { add(c) }
        }
        for c in builtIns where found[c.name] == nil { add(c) }
        return found.values.sorted { $0.name < $1.name }
    }

    /// `<dir>/<name>.md` → a command named `<prefix><name>`.
    nonisolated static func commands(in dir: URL, prefix: String) -> [AgentCommand] {
        entries(of: dir).compactMap { url in
            guard url.pathExtension == "md" else { return nil }
            return AgentCommand(name: prefix + url.deletingPathExtension().lastPathComponent,
                                description: description(of: url), isSkill: false, path: url.path)
        }
    }

    /// `<dir>/<name>/SKILL.md` → a skill named `<prefix><name>`.
    nonisolated static func skills(in dir: URL, prefix: String) -> [AgentCommand] {
        entries(of: dir).compactMap { folder in
            let skill = folder.appendingPathComponent("SKILL.md")
            guard FileManager.default.fileExists(atPath: skill.path) else { return nil }
            return AgentCommand(name: prefix + folder.lastPathComponent, description: description(of: skill), isSkill: true, path: skill.path)
        }
    }

    /// The `description:` line of a file's front matter, first sentence, or empty.
    nonisolated static func description(of file: URL) -> String {
        guard let text = try? String(contentsOf: file, encoding: .utf8), text.hasPrefix("---") else { return "" }
        let body = text.dropFirst(3)
        guard let end = body.range(of: "\n---") else { return "" }
        for line in body[..<end.lowerBound].split(separator: "\n") where line.hasPrefix("description:") {
            var value = line.dropFirst("description:".count).trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 { value = String(value.dropFirst().dropLast()) }
            if let dot = value.range(of: ". ") { value = String(value[..<dot.lowerBound]) + "." }
            return String(value.prefix(120))
        }
        return ""
    }

    struct Plugin: Equatable { let name: String; let url: URL }

    /// `<cache>/<marketplace>/<plugin>/<version>`: one entry per plugin, its newest version.
    nonisolated static func newestPlugins(in cache: URL) -> [Plugin] {
        var out: [Plugin] = []
        for marketplace in entries(of: cache) {
            for plugin in entries(of: marketplace) {
                let versions = entries(of: plugin).map(\.lastPathComponent)
                    .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
                if let newest = versions.first {
                    out.append(Plugin(name: plugin.lastPathComponent, url: plugin.appendingPathComponent(newest)))
                }
            }
        }
        return out
    }

    private nonisolated static func entries(of dir: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
