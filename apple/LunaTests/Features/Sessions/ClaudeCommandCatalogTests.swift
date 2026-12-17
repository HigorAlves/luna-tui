import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The palette's list, read from where Claude Code keeps its commands and skills.
struct ClaudeCommandCatalogTests {
    /// A home with one command, one skill, and a plugin in two versions.
    private func fixtureHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("luna-catalog-\(UUID().uuidString)")
        func write(_ rel: String, _ text: String) throws {
            let url = home.appendingPathComponent(rel)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try write(".claude/commands/review.md", "---\ndescription: Review the diff. Then more words here.\n---\nbody")
        try write(".claude/skills/graphify/SKILL.md", "---\nname: graphify\ndescription: \"Turn any input into a graph\"\n---\n")
        try write(".claude/skills/noskill/notes.md", "not a skill")
        try write(".claude/plugins/cache/orc/orc/0.22.0/skills/tdd/SKILL.md", "---\ndescription: old\n---\n")
        try write(".claude/plugins/cache/orc/orc/0.25.0/skills/tdd/SKILL.md", "---\ndescription: Red, green, refactor.\n---\n")
        try write(".claude/plugins/cache/orc/orc/0.25.0/commands/plan.md", "---\ndescription: Plan a feature\nargument-hint: x\n---\n")
        try write("proj/.claude/commands/deploy.md", "no front matter")
        return home
    }

    @Test func commandsAndSkillsAreReadWithTheirDescriptions() throws {
        let home = try fixtureHome()
        let all = ClaudeCommandCatalog.scan(home: home, project: home.appendingPathComponent("proj"))
        let names = all.map(\.name)
        #expect(names.contains("review") && names.contains("graphify") && names.contains("orc:tdd") && names.contains("orc:plan") && names.contains("deploy"))
        #expect(!names.contains("noskill"), "a folder without SKILL.md is not a skill")
        #expect(all.first { $0.name == "review" }?.description == "Review the diff.")
        #expect(all.first { $0.name == "review" }?.isSkill == false)
        #expect(all.first { $0.name == "graphify" }?.description == "Turn any input into a graph")
        #expect(all.first { $0.name == "graphify" }?.isSkill == true)
        #expect(all.first { $0.name == "orc:tdd" }?.description == "Red, green, refactor.", "the newest version wins")
        #expect(all.first { $0.name == "deploy" }?.description == "")
        #expect(all.first { $0.name == "compact" }?.isSkill == false, "built-ins come along")
        #expect(names == names.sorted())
    }

    @Test func theNewestPluginVersionIsPicked() throws {
        let home = try fixtureHome()
        let plugins = ClaudeCommandCatalog.newestPlugins(in: home.appendingPathComponent(".claude/plugins/cache"))
        #expect(plugins.map(\.name) == ["orc"])
        #expect(plugins.first?.url.lastPathComponent == "0.25.0")
    }

    @Test func aMissingHomeYieldsOnlyTheBuiltIns() {
        let none = ClaudeCommandCatalog.scan(home: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"))
        #expect(none.map(\.name) == ClaudeCommandCatalog.builtIns.map(\.name).sorted())
    }
}
