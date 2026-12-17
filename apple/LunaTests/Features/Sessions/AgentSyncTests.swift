import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// One home for skills (Labs: Session tools), on temp folders only: never the
/// real ~/.agents, ~/.claude or ~/.codex.
struct AgentSyncTests {
    private func rig() throws -> (AgentSync, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agent-sync-\(UUID().uuidString)")
        let sync = AgentSync(home: root.appendingPathComponent("home"), record: root.appendingPathComponent("Luna/skill-links.json"))
        for skill in ["tdd", "graphify"] {
            try FileManager.default.createDirectory(at: sync.source.appendingPathComponent(skill), withIntermediateDirectories: true)
            try Data("# \(skill)".utf8).write(to: sync.source.appendingPathComponent(skill).appendingPathComponent("SKILL.md"))
        }
        return (sync, root)
    }

    @Test func thePlanLinksEachSkillIntoEachCLI() throws {
        let (sync, root) = try rig()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(AgentSync.live == nil, "never this Mac's folders in the test host")
        let plan = sync.plan()
        #expect(plan.count == 4)
        #expect(plan.allSatisfy { $0.kind == .link })
        #expect(plan.map { $0.line(home: sync.home) }.contains("+ ~/.claude/skills/tdd → ~/.agents/skills/tdd"))
        #expect(plan.map { $0.line(home: sync.home) }.contains("+ ~/.codex/skills/graphify → ~/.agents/skills/graphify"))
    }

    @Test func aRealFolderOrAnotherLinkIsNeverReplacedButReported() throws {
        let (sync, root) = try rig()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let own = sync.home.appendingPathComponent(".claude/skills/tdd")
        try fm.createDirectory(at: own, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: own.appendingPathComponent("SKILL.md"))
        let elsewhere = root.appendingPathComponent("elsewhere")
        try fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try fm.createDirectory(at: sync.home.appendingPathComponent(".codex/skills"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: sync.home.appendingPathComponent(".codex/skills/tdd"), withDestinationURL: elsewhere)
        let plan = sync.plan()
        #expect(plan.first { $0.cli == "Claude Code" && $0.skill == "tdd" }?.kind == .realFolder)
        #expect(plan.first { $0.cli == "Codex" && $0.skill == "tdd" }?.kind == .otherLink)
        try sync.link(plan)
        #expect(try String(contentsOf: own.appendingPathComponent("SKILL.md"), encoding: .utf8) == "mine", "left as it is")
        #expect(try fm.destinationOfSymbolicLink(atPath: sync.home.appendingPathComponent(".codex/skills/tdd").path) == elsewhere.path)
        #expect(sync.made.count == 2, "only graphify, twice")
        #expect(sync.plan().filter { $0.skill == "graphify" }.allSatisfy { $0.kind == .linked })
    }

    @Test func linkIsRefusedWhenAPlaceWasTakenSinceShown() throws {
        let (sync, root) = try rig()
        defer { try? FileManager.default.removeItem(at: root) }
        let shown = sync.plan()
        try FileManager.default.createDirectory(at: sync.home.appendingPathComponent(".claude/skills/graphify"), withIntermediateDirectories: true)
        #expect(throws: AgentSync.Problem.changedSinceShown) { try sync.link(shown) }
        #expect(sync.made.isEmpty)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: sync.home.appendingPathComponent(".claude/skills/tdd").path)) == nil,
                "nothing linked at all")
    }

    @Test func unlinkRemovesOnlyTheLinksLunaMadeAndBacksTheRecordUp() throws {
        let (sync, root) = try rig()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        try sync.link(sync.plan(), now: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(sync.unlinkPlan().count == 4)
        // The user swaps one of them for a folder of their own: it isn't Luna's to remove.
        let swapped = sync.home.appendingPathComponent(".codex/skills/tdd")
        try fm.removeItem(at: swapped)
        try fm.createDirectory(at: swapped, withIntermediateDirectories: true)
        #expect(sync.unlinkPlan().count == 3)
        try sync.unlink(now: Date(timeIntervalSince1970: 1_800_000_100))
        var dir: ObjCBool = false
        #expect(fm.fileExists(atPath: swapped.path, isDirectory: &dir) && dir.boolValue)
        #expect((try? fm.destinationOfSymbolicLink(atPath: sync.home.appendingPathComponent(".claude/skills/tdd").path)) == nil)
        #expect(fm.fileExists(atPath: sync.source.appendingPathComponent("tdd/SKILL.md").path), "the one home is never touched")
        #expect(sync.made.isEmpty)
        let backups = try fm.contentsOfDirectory(atPath: sync.record.deletingLastPathComponent().path).filter { $0.hasPrefix("skill-links.json.bak-") }
        #expect(backups.count == 1)
    }
}
