import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// A harness's recipe: what it may say, what Luna fills, where plugins ship them.
struct HarnessRecipeTests {
    let orc = """
    {"schema":1,"name":"orc flow","agent":"claude-code","needsPlugin":"orc",
     "start":"/orc:flow {{task.title}}\\n\\n{{task.notes}}\\n\\nAcceptance:\\n{{task.subtasks}}",
     "reply":"{{comment}}","phases":["triage","rfc","plan","start","implement","qa","ship","address","cleanup"],"doneWhen":"prMerged"}
    """

    @Test func aRecipeDecodesWithItsDefaults() throws {
        let r = try JSONDecoder().decode(HarnessRecipe.self, from: Data(orc.utf8))
        #expect(r.name == "orc flow" && r.agent == .claudeCode && r.needsPlugin == "orc" && r.phases.count == 9 && r.doneWhen == .prMerged)
        #expect(r.problem == nil)
        let bare = try JSONDecoder().decode(HarnessRecipe.self, from: Data(#"{"name":"Mine"}"#.utf8))
        #expect(bare.start == "{{task.brief}}" && bare.reply == "{{comment}}" && bare.agent == .claudeCode && bare.schema == 1)
    }

    @Test func aRecipeNamingAnythingElseIsRefused() throws {
        var r = try JSONDecoder().decode(HarnessRecipe.self, from: Data(orc.utf8))
        r.start = "Do {{task.title}} and read {{env.HOME}}"
        #expect(HarnessRecipe.unknownPlaceholders(in: r.start) == ["env.HOME"])
        #expect(r.problem?.contains("{{env.HOME}}") == true)
        r.start = "{{task.title}}"; r.schema = 2
        #expect(r.problem?.contains("schema 2") == true)
        r.schema = 1; r.name = " "
        #expect(r.problem == "It has no name.")
    }

    @Test func theTicketFillsTheTemplateAndNothingElse() throws {
        let r = try JSONDecoder().decode(HarnessRecipe.self, from: Data(orc.utf8))
        var b = Board()
        let p = BoardProject(name: "luna-notch")
        b.projects = [p]
        var t = BoardTask(number: 29, title: "Today tab layout", brief: "Read height, buddy on the rail.", columnId: BoardStage.plan.rawValue, order: 1)
        t.projectId = p.id
        t.checklist = [BoardCheck(text: "three rows"), BoardCheck(text: "capture opens", done: true)]
        b.tasks = [t]
        #expect(HarnessPrompt.start(r, task: t, board: b)
                == "/orc:flow Today tab layout\n\nRead height, buddy on the rail.\n\nAcceptance:\n- [ ] three rows\n- [x] capture opens")
        #expect(HarnessPrompt.values(task: t, board: b)["task.id"] == "LUNA-29")
        #expect(HarnessPrompt.reply(r, comment: "Keep 248") == "Keep 248")
        let builtIn = HarnessRecipe.builtIns[0]
        #expect(HarnessPrompt.start(builtIn, task: t, board: b) == BoardLogic.briefPrompt(for: t), "the built-ins send the ticket as written")
        var empty = t; empty.brief = ""; empty.checklist = []
        #expect(!HarnessPrompt.start(r, task: empty, board: b).contains("\n\n\n"), "empty values leave no holes")
    }

    @Test func pluginsAreFoundByTheirRecipeAndABadOneIsSaidWhy() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "luna-harness-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let orcDir = root.appending(path: "orc/0.28.0"), badDir = root.appending(path: "bad/1"), plainDir = root.appending(path: "plain/1")
        for d in [orcDir, badDir, plainDir] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try Data(orc.utf8).write(to: orcDir.appending(path: "luna-harness.json"))
        try Data(#"{"name":"Bad","start":"{{secret}}"}"#.utf8).write(to: badDir.appending(path: "luna-harness.json"))
        let registry: [String: Any] = ["version": 2, "plugins": [
            "orc@orc": [["scope": "user", "installPath": orcDir.path]],
            "bad@x": [["scope": "user", "installPath": badDir.path]],
            "plain@x": [["scope": "user", "installPath": plainDir.path]],
        ]]
        let file = root.appending(path: "installed_plugins.json")
        try JSONSerialization.data(withJSONObject: registry).write(to: file)
        let found = HarnessCatalog.scan(pluginsFile: file)
        #expect(found.recipes.map(\.id) == ["plugin.orc"] && found.recipes[0].source == .plugin("orc"))
        #expect(found.refused.map(\.plugin) == ["bad"] && found.refused[0].why.contains("{{secret}}"))
        #expect(found.installed == ["orc", "bad", "plain"])
        #expect(HarnessCatalog.scan(pluginsFile: root.appending(path: "missing.json")).recipes.isEmpty)
    }

    @Test @MainActor func theCatalogPutsTheBuiltInsFirst() {
        let catalog = HarnessCatalog(pluginsFile: URL(fileURLWithPath: "/nonexistent"))
        let mine = HarnessRecipe(id: "user.1", name: "Mine", agent: .codex, start: "{{task.title}}")
        #expect(catalog.all(user: [mine]).map(\.id) == [HarnessRecipe.claudeCodeId, HarnessRecipe.codexId, "user.1"])
        #expect(catalog.recipe("user.1", user: [mine]).agent == .codex)
        #expect(catalog.recipe("gone", user: []).id == HarnessRecipe.claudeCodeId, "a recipe that went away falls back to Claude Code")
    }
}
