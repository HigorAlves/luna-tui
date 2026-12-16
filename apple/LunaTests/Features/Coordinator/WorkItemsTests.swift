import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The coordinator in the window (Labs: Session tools, GxCoordinator pin
/// 39): its Work list grouped as the canvas draws it (Needs you · Blocked ·
/// Moving · Done), a thread's waiting card making its item Needs you, the
/// plan card's words, the hero's Coordinator, threads nested under their
/// coordinator in the sidebar.
@MainActor
struct WorkItemsTests {
    private let items = [
        WorkItem(id: "W1", title: "Release on PostToolUse", status: .done, thread: "Mod side", note: "PR #33 opened"),
        WorkItem(id: "W2", title: "cancelHeld by tool id", status: .moving, thread: "HookServer release", note: "3 files"),
        WorkItem(id: "W3", title: "Tests for both", status: .blocked, note: "waits on W2"),
        WorkItem(id: "W10", title: "Changelog", status: .moving),
    ]

    @Test func itemsAreGroupedAndOrderedAsTheCanvas() {
        let groups = WorkItems.groups(items, waiting: [])
        #expect(groups.map(\.status) == [.blocked, .moving, .done], "an empty group isn't drawn")
        #expect(groups[1].items.map(\.id) == ["W2", "W10"], "W2 before W10: by number")
        #expect(WorkItems.header(groups[1]) == "Moving · 2")
        #expect(WorkItems.subline(items[2]) == "W3 · waits on W2")
        #expect(WorkItems.subline(items[0]) == "W1 · Mod side · PR #33 opened")
        #expect(WorkItems.count(items) == "4 items")
    }

    @Test func aThreadsWaitingCardMakesItsItemNeedYou() {
        let groups = WorkItems.groups(items, waiting: ["HookServer release"])
        #expect(groups.first?.status == .needsYou)
        #expect(groups.first?.items.map(\.id) == ["W2"])
        #expect(groups.first(where: { $0.status == .moving })?.items.map(\.id) == ["W10"])
        // A done item stays done whatever its thread asks next.
        let done = WorkItems.groups(items, waiting: ["Mod side"])
        #expect(done.first(where: { $0.status == .done })?.items.map(\.id) == ["W1"])
    }

    @Test func thePlanCardSaysWhatStarts() {
        let spec = CoordinatorTools.ThreadSpec(name: "Mod side", prompt: "p", engine: .claudeCode, branch: "luna/held-mod")
        #expect(CoordinatorPlanCard.startTitle(3) == "Start 3 threads")
        #expect(CoordinatorPlanCard.startTitle(1) == "Start 1 thread")
        #expect(CoordinatorPlanCard.line(spec) == "Claude Code · luna/held-mod")
        #expect(CoordinatorPlanCard.heading(3) == "Plan: 3 threads, each in its own worktree")
    }

    @Test func theHeroOffersACoordinatorOnClaudeAndCodex() {
        #expect(AgentComposer.offersCoordinator(.claudeCode))
        #expect(AgentComposer.offersCoordinator(.codex))
        #expect(!AgentComposer.offersCoordinator(.apple), "Luna's MCP reaches Claude Code and Codex only")
    }

    @Test func threadsNestUnderTheirCoordinatorInTheSidebar() {
        var lead = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/luna-notch"), title: "Release the held cards")
        lead.leads = true
        lead.lastActivity = Date(timeIntervalSince1970: 100)
        var a = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/luna-notch-worktrees/held-mod"), title: "Mod side")
        a.coordinator = lead.id
        a.lastActivity = Date(timeIntervalSince1970: 300)
        var b = AgentSession(id: UUID(), kind: .codex, cwd: URL(fileURLWithPath: "/tmp/luna-notch-worktrees/held-tests"), title: "Tests for both")
        b.coordinator = lead.id
        b.lastActivity = Date(timeIntervalSince1970: 200)
        let other = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/luna-notch"), title: "Other")
        let nested = SessionGroups.make(own: [lead, a, b, other], terminal: [], nest: true)
        #expect(nested.count == 1, "the threads' worktree folders join the coordinator's")
        let rows = nested[0].rows
        let at = rows.firstIndex { $0.title == "Release the held cards" }!
        #expect(rows[at + 1].title == "Mod side" && rows[at + 1].nested)
        #expect(rows[at + 2].title == "Tests for both" && rows[at + 2].nested)
        #expect(rows[at].subline.hasPrefix("Coordinator · 2 threads"))
        let flat = SessionGroups.make(own: [lead, a, b, other], terminal: [], nest: false)
        #expect(flat.count == 3, "off: by folder, as before")
        #expect(!flat.flatMap { $0.rows }.contains { $0.nested })
    }
}
