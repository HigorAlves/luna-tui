import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The recipe sheet's decisions (`HarnessRecipe.dc.html`): the plugin list,
/// the placeholder fix, phases, Edit a copy and Save.
struct RecipeSheetTests {
    private var orc: HarnessRecipe {
        var r = HarnessRecipe(id: "plugin.orc", name: "orc flow", agent: .claudeCode, needsPlugin: "orc",
                              start: "/orc:flow {{task.title}}", source: .plugin("orc"))
        r.phases = ["Plan", "Start", "Implement", "QA", "Ship"]
        return r
    }

    // MARK: - Needs a plugin

    @Test func thePluginListIsWhatClaudeCodeHasInstalled() {
        let installed = ["orc": "0.31.0", "superpowers": "5.2.0", "luna": "0.5.0"]
        let rows = RecipeEditing.pluginRows(installed: installed, recipes: [orc], chosen: "orcc")
        #expect(rows.map(\.id) == ["", "orc", "superpowers", "orcc", "luna"])
        #expect(rows[0].title == "None" && rows[0].detail == "The ticket as written; nothing checked")
        #expect(rows[1].detail == "0.31.0 · its own recipe: orc flow")
        #expect(rows[2].detail == "5.2.0")
        #expect(rows[3].detail == "Not installed in Claude Code", "an old recipe's typed name is shown, not lost")
        #expect(rows[4].disabled && rows[4].detail == "Luna's own mod · kept out of Luna's runs")
        #expect(!rows.dropLast().contains { $0.disabled })
        #expect(RecipeEditing.pluginRows(installed: installed, recipes: [], chosen: "orc").count == 4, "an installed pick isn't listed twice")
    }

    @Test func underTheChipTheRecipeSaysWhetherStartWillFindIt() {
        let installed = ["orc": "0.31.0"]
        #expect(RecipeEditing.pluginState(needs: "orc", installed: installed, engine: .claudeCode) == .installed("0.31.0"))
        #expect(RecipeEditing.pluginState(needs: "orcc", installed: installed, engine: .claudeCodeAPI) == .missing("orcc"))
        #expect(RecipeEditing.pluginState(needs: nil, installed: installed, engine: .claudeCode) == .none)
        #expect(RecipeEditing.pluginState(needs: "orc", installed: [:], engine: .claudeCode) == .unread)
        #expect(RecipeEditing.pluginState(needs: "orc", installed: installed, engine: .codex) == .notClaude("Codex"))
        #expect(RecipeEditing.pluginState(needs: "orc", installed: installed, engine: .apple) == .notClaude("Apple Intelligence"))
        #expect(RecipeEditing.installCommand("orc") == "claude plugin install orc")
    }

    @Test func theCatalogReadsEachPluginsVersion() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "luna-versions-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let registry: [String: Any] = ["version": 2, "plugins": [
            "orc@orc": [["scope": "user", "installPath": root.path, "version": "0.31.0"]],
            "plain@x": [["scope": "user", "installPath": root.path]],
        ]]
        let file = root.appending(path: "installed_plugins.json")
        try JSONSerialization.data(withJSONObject: registry).write(to: file)
        #expect(HarnessCatalog.scan(pluginsFile: file).versions == ["orc": "0.31.0", "plain": ""])
    }

    // MARK: - Placeholders

    @Test func anUnknownPlaceholderIsMarkedWithItsLikelyFix() {
        #expect(RecipeEditing.suggestion(for: "task.titel") == "task.title")
        #expect(RecipeEditing.suggestion(for: "task.descripton") == "task.description")
        #expect(RecipeEditing.suggestion(for: "secret") == nil, "nothing near enough is no guess")
        #expect(RecipeEditing.replacing("task.titel", with: "task.title", in: "/orc:flow {{task.titel}} {{ task.titel }}")
                == "/orc:flow {{task.title}} {{task.title}}")
        let tokens = RecipeEditing.tokens(in: "/orc:flow {{task.titel}}\n{{project.name}}")
        #expect(tokens.map(\.name) == ["task.titel", "project.name"] && tokens.map(\.known) == [false, true])
        #expect(tokens[0].range == NSRange(location: 10, length: 14))
        var r = HarnessRecipe(id: "user.1", name: "Mine", agent: .claudeCode, start: "/orc:flow {{task.titel}}")
        #expect(RecipeEditing.firstUnknown(r)?.name == "task.titel")
        r.start = "/orc:flow {{task.title}}"; r.reply = "{{coment}}"
        #expect(RecipeEditing.firstUnknown(r)?.inReply == true)
        #expect(RecipeEditing.suggestion(for: "coment", among: HarnessRecipe.placeholders) == "comment")
    }

    @Test func saveWaitsWhileSomethingIsWrong() {
        var r = HarnessRecipe(id: "user.1", name: "Mine", agent: .claudeCode, start: "/orc:flow {{task.titel}}")
        #expect(!RecipeEditing.canSave(r))
        #expect(RecipeEditing.footLine(r) == (false, "Save waits until every placeholder is one Luna fills."))
        r.start = "/orc:flow {{task.title}}"
        #expect(RecipeEditing.canSave(r) && RecipeEditing.footLine(r) == (true, "Every placeholder is one Luna knows"))
        r.name = " "
        #expect(!RecipeEditing.canSave(r) && RecipeEditing.footLine(r).text == "Save waits for a name.")
        #expect(!RecipeEditing.canSave(orc), "a plugin's recipe is read only")
    }

    // MARK: - Phases, Edit a copy

    @Test func phasesAreAddedRemovedAndReordered() {
        var p = RecipeEditing.adding("  Plan ", to: [])
        p = RecipeEditing.adding("", to: p)
        p = RecipeEditing.adding("Build", to: p)
        p = RecipeEditing.adding("Ship", to: p)
        #expect(p == ["Plan", "Build", "Ship"])
        #expect(RecipeEditing.moving(from: 2, to: 0, in: p) == ["Ship", "Plan", "Build"])
        #expect(RecipeEditing.moving(from: 0, to: 2, in: p) == ["Build", "Ship", "Plan"])
        #expect(RecipeEditing.moving(from: 5, to: 0, in: p) == p)
        #expect(RecipeEditing.removing(at: 1, from: p) == ["Plan", "Ship"])
        #expect(RecipeEditing.removing(at: 9, from: p) == p)
    }

    @Test func editACopyMakesItYoursBesideIt() {
        var plugin = orc
        plugin.needsPlugin = nil
        let copy = RecipeEditing.copy(of: plugin, id: "user.copy")
        #expect(copy.id == "user.copy" && copy.name == "orc flow copy" && copy.source == .user)
        #expect(copy.needsPlugin == "orc", "it still needs the plugin it came from")
        #expect(copy.start == plugin.start && copy.phases == plugin.phases && copy.doneWhen == plugin.doneWhen)
        #expect(RecipeEditing.canSave(copy))
        let builtIn = RecipeEditing.copy(of: HarnessRecipe.builtIns[1])
        #expect(builtIn.id.hasPrefix("user.") && builtIn.name == "Codex copy" && builtIn.agent == .codex && builtIn.needsPlugin == nil)
        #expect(RecipeEditing.readOnlyLine(orc) == "Read only: the plugin keeps it up to date. Needs orc, filled in for you.")
        #expect(RecipeEditing.sourceLine(copy) == "Yours · kept with the board")
    }

    @Test func thePreviewIsFilledFromTheNewestTicketElseASample() {
        var b = Board()
        var old = BoardTask(number: 1, title: "Old", columnId: BoardStage.intake.rawValue, order: 1); old.createdAt = Date(timeIntervalSince1970: 1)
        let new = BoardTask(number: 2, title: "New", columnId: BoardStage.intake.rawValue, order: 2)
        b.tasks = [old, new]
        #expect(RecipeEditing.previewTickets(b).first?.title == "New")
        #expect(RecipeEditing.previewTitle(nil, board: b) == "As a sample ticket would send it")
        let s = RecipeEditing.sample
        #expect(HarnessPrompt.fill("/orc:flow {{task.title}}", values: HarnessPrompt.values(task: s.task, board: s.board)) == "/orc:flow Board: fixed stages")
    }
}
