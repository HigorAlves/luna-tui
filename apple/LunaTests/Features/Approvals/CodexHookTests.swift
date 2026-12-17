import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Codex in a terminal, through its own hooks (Labs: Session tools): Luna's
/// entries in `~/.codex/hooks.json` (temp folders only here), installed and
/// removed only from the click after the lines are shown, with a dated backup;
/// the events reach `HookServer` as `codex-terminal` sessions.
@MainActor
@Suite(.serialized)
struct CodexHookTests {
    private let command = "/usr/bin/osascript -l JavaScript '/L/Luna/codex/luna-codex-hook.js'"

    private func object(_ data: Data?) -> [String: Any] {
        data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
    }

    private func handlers(_ data: Data?, _ event: String) -> [[String: Any]] {
        let groups = (object(data)["hooks"] as? [String: Any])?[event] as? [[String: Any]] ?? []
        return groups.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }
    }

    private let userHooks = Data(#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]},"x":1}"#.utf8)

    @Test func installIntoNoFileAddsLunasHandlerToEachEvent() throws {
        let data = try CodexHooks.install(nil, command: command)
        for (event, timeout) in CodexHooks.events {
            let h = handlers(data, event)
            #expect(h.count == 1, "\(event)")
            #expect(h.first?["type"] as? String == "command")
            #expect(h.first?["command"] as? String == command)
            #expect(h.first?["timeout"] as? Int == timeout)
        }
        #expect(CodexHooks.events.map(\.name) == ["SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest", "Stop", "Interrupt"])
        #expect(!CodexHooks.events.map(\.name).contains("PostToolUse"), "a tool's output never leaves Codex")
        #expect(CodexHooks.installed(data, command: command))
        #expect(!CodexHooks.installed(nil, command: command))
    }

    @Test func installKeepsTheUsersHooksAndNeverDoublesLunas() throws {
        let once = try CodexHooks.install(userHooks, command: command)
        let twice = try CodexHooks.install(once, command: command)
        #expect(handlers(twice, "Stop").compactMap { $0["command"] as? String } == ["say done", command])
        #expect(object(twice)["x"] as? Int == 1, "the rest of the file stays")
        let moved = try CodexHooks.install(twice, command: "/usr/bin/osascript -l JavaScript '/M/luna-codex-hook.js'")
        #expect(handlers(moved, "Stop").compactMap { $0["command"] as? String } == ["say done", "/usr/bin/osascript -l JavaScript '/M/luna-codex-hook.js'"],
                "a moved script replaces Luna's own entry")
        #expect(!CodexHooks.installed(moved, command: command), "the old command is no longer what Luna installs")
    }

    @Test func aFileThatIsntHooksJSONIsRefused() {
        #expect(throws: CodexHooks.Problem.self) { try CodexHooks.install(Data("not json".utf8), command: command) }
        #expect(throws: CodexHooks.Problem.self) { try CodexHooks.install(Data(#"{"hooks":[1]}"#.utf8), command: command) }
    }

    @Test func removeTakesOutOnlyLunasEntries() throws {
        let installed = try CodexHooks.install(userHooks, command: command)
        let removed = try #require(CodexHooks.uninstall(installed))
        #expect(handlers(removed, "Stop").compactMap { $0["command"] as? String } == ["say done"])
        #expect((object(removed)["hooks"] as? [String: Any])?.keys.sorted() == ["Stop"], "events left empty go")
        #expect(object(removed)["x"] as? Int == 1)
        #expect(CodexHooks.uninstall(userHooks) == nil, "nothing of Luna's: nothing to remove")
        let onlyOurs = try CodexHooks.install(nil, command: command)
        let empty = try #require(CodexHooks.uninstall(onlyOurs))
        #expect(CodexHooks.isEmpty(empty))
    }

    @Test func aHandlerIsLunasByItsScriptOnly() {
        #expect(CodexHooks.isOwn(["type": "command", "command": command]))
        #expect(CodexHooks.isOwn(["type": "command", "command": "/usr/bin/osascript -l JavaScript '/other/place/luna-codex-hook.js'"]))
        #expect(!CodexHooks.isOwn(["type": "command", "command": "say luna"]))
        #expect(CodexHooks.command(script: URL(fileURLWithPath: "/Users/me/Library/Application Support/Luna/codex/luna-codex-hook.js"))
                == "/usr/bin/osascript -l JavaScript '/Users/me/Library/Application Support/Luna/codex/luna-codex-hook.js'")
        #expect(CodexHooks.command(script: URL(fileURLWithPath: "/a/it's/luna-codex-hook.js")) == #"/usr/bin/osascript -l JavaScript '/a/it'\''s/luna-codex-hook.js'"#)
    }

    // MARK: - The edit, in a temp folder

    private func temp() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-hooks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func applyingBacksUpFirstAndRefusesAFileChangedSinceShown() throws {
        let dir = try temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("hooks.json")
        try userHooks.write(to: file)
        let edit = ConfigEdit(file: file, original: userHooks, edited: try CodexHooks.install(userHooks, command: command))
        #expect(edit.changes.contains { $0.mark == .added && $0.text.contains("luna-codex-hook.js") })
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try edit.apply(now: now)
        #expect(CodexHooks.installed(try Data(contentsOf: file), command: command))
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("hooks.json.bak-") }
        #expect(backups.count == 1)
        #expect(try Data(contentsOf: dir.appendingPathComponent(backups[0])) == userHooks)

        let stale = ConfigEdit(file: file, original: userHooks, edited: Data("{}".utf8))
        #expect(throws: ConfigEdit.Problem.changedSinceShown) { try stale.apply(now: now) }
        #expect(CodexHooks.installed(try Data(contentsOf: file), command: command), "nothing written")
    }

    @Test func aNewFileHasNoBackupAndADeletedOneIsBackedUp() throws {
        let dir = try temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("hooks.json")
        let made = try CodexHooks.install(nil, command: command)
        try ConfigEdit(file: file, original: nil, edited: made).apply()
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["hooks.json"])
        #expect(throws: ConfigEdit.Problem.changedSinceShown) { try ConfigEdit(file: file, original: nil, edited: made).apply() }
        try ConfigEdit(file: file, original: made, edited: nil).apply()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).contains { $0.hasPrefix("hooks.json.bak-") })
    }

    @Test func removalDeletesTheFileOnlyWhenLunaMadeIt() throws {
        let file = URL(fileURLWithPath: "/tmp/never-written/hooks.json")
        let ours = try CodexHooks.install(nil, command: command)
        #expect(CodexHooks.removal(file: file, current: ours, created: true)?.edited == nil)
        let kept = try #require(CodexHooks.removal(file: file, current: ours, created: false)?.edited)
        #expect(CodexHooks.isEmpty(kept))
        #expect(CodexHooks.removal(file: file, current: userHooks, created: true) == nil)
        let mixed = try CodexHooks.install(userHooks, command: command)
        #expect(CodexHooks.removal(file: file, current: mixed, created: true)?.edited != nil, "the user's hooks keep the file")
    }

    // MARK: - Into HookServer

    private func reset() { IslandState.shared.tasks.removeAll { $0.id.hasPrefix("claude_") } }

    @Test func codexTerminalEventsAreCodexSessions() {
        reset()
        let payload: [String: Any] = ["hook_event_name": "UserPromptSubmit", "session_id": "cx-1", "cwd": "/w/release",
                                      "prompt": "run the dry run", "agent": CodexHooks.agent]
        HookServer.shared.processEvent(name: "UserPromptSubmit", payload: payload)
        let task = IslandState.shared.tasks.first { $0.id == HookServer.taskId(forSession: "cx-1") }
        #expect(task?.agentKind == .codex)
        #expect(task?.state == .thinking)
        HookServer.shared.processEvent(name: "Interrupt", payload: ["hook_event_name": "Interrupt", "session_id": "cx-1", "agent": CodexHooks.agent])
        #expect(IslandState.shared.tasks.first { $0.id == HookServer.taskId(forSession: "cx-1") }?.state == .idle, "an interrupt ends the turn")
        HookServer.shared.processEvent(name: "PreToolUse", payload: ["hook_event_name": "PreToolUse", "session_id": "cl-1", "cwd": "/w/x"])
        #expect(IslandState.shared.tasks.first { $0.id == HookServer.taskId(forSession: "cl-1") }?.agentKind == .claudeCode)
        reset()
    }

    @Test func codexIsNeverToldToRememberARule() {
        let payload: [String: Any] = ["agent": CodexHooks.agent, "permission_suggestions": [["type": "addRules"]]]
        let always = ModBridge.permissionReply(decision: "always", payload: payload)
        #expect((always["decision"] as? [String: Any])?["behavior"] as? String == "allow")
        #expect((always["decision"] as? [String: Any])?["updatedPermissions"] == nil, "Codex fails closed on it")
        #expect(ModBridge.permissionReply(decision: "always", payload: ["permission_suggestions": [1]])["decision"].flatMap { ($0 as? [String: Any])?["updatedPermissions"] } != nil)
    }

    @Test func offTheFlagNothingOfCodexIsHeard() {
        #expect(CodexHooks.heard(["agent": CodexHooks.agent], flag: false) == false)
        #expect(CodexHooks.heard(["agent": CodexHooks.agent], flag: true))
        #expect(CodexHooks.heard(["session_id": "claude"], flag: false), "Claude Code's mod is not this flag's")
    }
}

/// The installer, on temp folders only: never `~/.codex` or Application Support.
@Suite struct CodexHookInstallerTests {
    private func rig() throws -> (CodexHookInstaller, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("codex-install-\(UUID().uuidString)")
        let home = root.appendingPathComponent(".codex"), support = root.appendingPathComponent("Luna")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let bundled = root.appendingPathComponent("luna-codex-hook.js")
        try Data("// bridge".utf8).write(to: bundled)
        let defaults = UserDefaults(suiteName: "codex-install-\(UUID().uuidString)")!
        return (CodexHookInstaller(codexHome: home, supportDir: support, bundledScript: bundled, defaults: defaults), root)
    }

    @Test func installThenRemoveLeavesNothingOfLunas() throws {
        let (i, root) = try rig()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(CodexHookInstaller.live == nil, "never this Mac's folders in the test host")
        #expect(!i.installed)
        let edit = try i.installEdit()
        #expect(edit.original == nil)
        try i.install(edit)
        #expect(i.installed)
        #expect(FileManager.default.fileExists(atPath: i.script.path))
        #expect(i.command.contains(i.script.path))
        let removal = try #require(i.removalEdit())
        #expect(removal.edited == nil, "Luna made the file: it goes")
        try i.remove(removal)
        #expect(!FileManager.default.fileExists(atPath: i.hooksFile.path))
        #expect(!FileManager.default.fileExists(atPath: i.script.path))
        #expect(i.removalEdit() == nil)
    }

    @Test func theUsersFileKeepsItsHooksAndIsBackedUp() throws {
        let (i, root) = try rig()
        defer { try? FileManager.default.removeItem(at: root) }
        let mine = Data(#"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}"#.utf8)
        try mine.write(to: i.hooksFile)
        try i.install(try i.installEdit())
        let removal = try #require(i.removalEdit())
        #expect(removal.edited != nil)
        try i.remove(removal)
        let left = try JSONSerialization.jsonObject(with: Data(contentsOf: i.hooksFile)) as? [String: Any]
        #expect(((left?["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]])?.count == 1)
        let backups = try FileManager.default.contentsOfDirectory(atPath: i.codexHome.path).filter { $0.hasPrefix("hooks.json.bak-") }
        #expect(backups.count == 2, "one before each write")
    }
}
