import Foundation

/// Autopilot (Labs: Session tools, GxAutomation pin 44), pure: per session,
/// off by default. Within its scope it answers a permission for you: reads,
/// searches (Read, Grep, Glob, LS) and test commands inside the session's
/// folder (links followed) are allowed; anything naming a path outside it is denied; a
/// question gets its recommended option only when that is ticked. It never
/// allows a push, a merge, `gh`, `rm -rf`, a network install, an edit, or a
/// command it can't read whole; everything else asks you exactly as today.
/// Its answers go through `HookServer.decide` / `answerQuestion`, the one path.
enum Autopilot {
    struct Settings: Codable, Equatable, Sendable {
        var on = false
        /// Allow reads, searches and tests in its folder.
        var allowWork = true
        /// Deny anything naming a path outside its folder.
        var denyOutside = true
        /// Answer questions with the recommended option.
        var answerQuestions = false
    }

    enum Verdict: Equatable, Sendable {
        case allow
        case deny(String)
        case ask
    }

    /// A session's autopilot as `HookServer` reads it: its rules, its folder, and where its answers are told.
    struct Pilot {
        let settings: Settings
        let cwd: URL
        /// The answer given (or asked), the tool and what it touched: logged and drawn on the session.
        let told: @MainActor (Verdict, String, String) -> Void
    }

    nonisolated static let readTools: Set<String> = ["Read", "Grep", "Glob", "LS"]

    /// The test commands it may allow: the words they start with.
    nonisolated static let testCommands: [[String]] = [["swift", "test"], ["npm", "test"], ["pnpm", "test"], ["pytest"],
                                                        ["cargo", "test"], ["go", "test"]]

    /// What it never allows, wherever it appears in a command.
    nonisolated static let neverWords = ["git push", "git merge", "gh ", "rm -rf", "rm -fr", " install", "curl ", "wget ",
                                         "brew ", "sudo ", "ssh ", "scp "]

    /// Shell punctuation it can't read past: a compound command asks you.
    nonisolated static let compound = [";", "&&", "||", "|", "`", "$(", ">", "<", "\n", "&"]

    nonisolated static func verdict(tool: String, input: [String: Any], cwd: URL, settings: Settings) -> Verdict {
        guard settings.on else { return .ask }
        let command = tool == "Bash" ? (input["command"] as? String ?? "") : ""
        let named = paths(tool: tool, input: input, command: command)
        if let outside = named.first(where: { !inside($0, cwd: cwd) }) {
            return settings.denyOutside ? .deny("Autopilot: \(outside) is outside this session's folder.") : .ask
        }
        guard settings.allowWork else { return .ask }
        if readTools.contains(tool) { return .allow }
        if tool == "Bash", isTestCommand(command) { return .allow }
        return .ask
    }

    /// A plain test command, nothing joined to it and nothing it never allows.
    nonisolated static func isTestCommand(_ command: String) -> Bool {
        let c = command.trimmingCharacters(in: .whitespaces)
        guard !c.isEmpty, !compound.contains(where: { c.contains($0) }),
              !neverWords.contains(where: { (" " + c + " ").contains($0) }) else { return false }
        let words = c.split(separator: " ").map(String.init)
        if words.first == "xcodebuild" { return words.contains("test") && !words.contains("-exportArchive") }
        return testCommands.contains { Array(words.prefix($0.count)) == $0 }
    }

    /// The paths a request names: a tool's file or folder, the folder a command runs in (Codex's `cwd`), a
    /// search pattern that leaves the folder (Glob's `pattern`, Grep's `glob`), a command's absolute, home or `..` words.
    nonisolated static func paths(tool: String, input: [String: Any], command: String) -> [String] {
        func leaves(_ word: String) -> Bool { word.hasPrefix("/") || word.hasPrefix("~") || word.contains("..") }
        var out = ["file_path", "path", "notebook_path", "cwd"].compactMap { input[$0] as? String }.filter { !$0.isEmpty }
        out += ["pattern", "glob"].filter { tool == "Glob" || $0 == "glob" }
            .compactMap { input[$0] as? String }.filter(leaves)
        if !command.isEmpty {
            out += command.split(separator: " ").map(String.init).filter(leaves)
        }
        return out
    }

    /// Inside the folder once `..`, `~` and symlinks are worked out: a link inside that leads out is outside.
    nonisolated static func inside(_ path: String, cwd: URL) -> Bool {
        let expanded = (path as NSString).expandingTildeInPath
        let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : cwd.appendingPathComponent(expanded)
        let root = resolved(cwd)
        let full = resolved(url)
        return full == root || full.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    /// A path with its links followed as far as they exist (a file not made yet keeps its name under its folder's real place).
    nonisolated static func resolved(_ url: URL) -> String {
        var head = url.standardizedFileURL
        var tail: [String] = []
        while head.path != "/", !FileManager.default.fileExists(atPath: head.path) {
            tail.insert(head.lastPathComponent, at: 0)
            head = head.deletingLastPathComponent()
        }
        return tail.reduce(head.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }.standardizedFileURL.path
    }

    /// The recommended option, only when ticked and the agent named one.
    nonisolated static func answer(_ q: PendingQuestion, settings: Settings) -> String? {
        guard settings.on, settings.answerQuestions, q.answerable else { return nil }
        return QuestionPick.onReturn(q)
    }

    /// What it did on one session: "allowed 4, asked you 1".
    struct Log: Codable, Equatable, Sendable {
        var allowed = 0
        var denied = 0
        var answered = 0
        var asked = 0

        mutating func note(_ v: Verdict) {
            switch v {
            case .allow: allowed += 1
            case .deny: denied += 1
            case .ask: asked += 1
            }
        }

        var line: String {
            let parts = [(allowed, "allowed"), (denied, "denied"), (answered, "answered")].filter { $0.0 > 0 }.map { "\($0.1) \($0.0)" }
                + (asked > 0 ? ["asked you \(asked)"] : [])
            return parts.isEmpty ? "nothing yet" : parts.joined(separator: ", ")
        }
    }

    /// The thread's marker for one answer.
    nonisolated static func marker(_ v: Verdict, tool: String, detail: String) -> String {
        let what = detail.isEmpty ? tool : "\(tool): \(String(detail.prefix(80)))"
        switch v {
        case .allow: return "Autopilot allowed \(what)"
        case .deny: return "Autopilot denied \(what)"
        case .ask: return "Autopilot asked you about \(what)"
        }
    }
}
