import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Claude's `ExitPlanMode` is a plan waiting on you, not a generic approval:
/// it carries the plan's Markdown, a deny can carry your review (Claude keeps
/// planning and rewrites it), and an allow takes the session out of plan mode.
@Suite(.tags(.process))
struct PlanApprovalTests {
    static let plan = "# Timeout for paused hooks\n\nA Stop with background tasks pauses the card.\n\n## Steps\n\n1. Add `pauseTimeout`.\n2. Start a timer.\n"

    @Test func anExitPlanModeRequestCarriesItsPlan() {
        #expect(HookServer.planText(tool: "ExitPlanMode", input: ["plan": Self.plan]) == Self.plan)
        #expect(HookServer.planText(tool: "Write", input: ["plan": Self.plan]) == nil, "only ExitPlanMode is a plan")
        #expect(HookServer.planText(tool: "ExitPlanMode", input: ["plan": "  \n"]) == nil, "an empty plan is none")
    }

    @Test func aHeldPlanIsAPlanInTheSession() {
        var info = ApprovalInfo(sessionId: "s", tool: "ExitPlanMode", command: "ExitPlanMode")
        info.plan = Self.plan
        let approval = AgentApproval(held: info)
        #expect(approval.kind == .plan)
        #expect(approval.plan == Self.plan)
        #expect(approval.detail == "Timeout for paused hooks", "the plan's first heading names it")
        #expect(AgentApproval(held: ApprovalInfo(sessionId: "s", tool: "Bash", command: "ls")).plan == nil)
    }

    @Test func aDenyCanCarryTheUsersWords() {
        let body = HookServer.streamDecision("deny", payload: [:], message: "Why 120 s?")
        #expect(body["behavior"] as? String == "deny")
        #expect(body["message"] as? String == "Why 120 s?")
        let plain = HookServer.streamDecision("deny", payload: [:])
        #expect(plain["message"] as? String == "Denied from Luna", "no words: the old message")
        let mod = ModBridge.permissionReply(decision: "deny", payload: [:], message: "Keep the card")
        #expect((mod["decision"] as? [String: Any])?["message"] as? String == "Keep the card")
        let allow = HookServer.streamDecision("allow", payload: ["tool_input": ["plan": "p"]], message: "ignored")
        #expect(allow["message"] == nil, "an allow carries no message")
    }

    /// Approved, the plan's session leaves plan mode: its next turn builds.
    @MainActor
    @Test func anApprovedPlanTakesItsSessionOutOfPlanMode() async throws {
        let held = HookServer.HeldRequests()
        var made: [FakeTransport] = []
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in let f = FakeTransport(); made.append(f); return f }, held: held)
        let a = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/w"), mode: "plan")
        made[0].feed.yield(.started(sessionId: "plan-1"))
        await soon { store.sessions[0].agentSessionId == "plan-1" }
        held.approvedPlans = ["plan-1"]
        await soon { store.sessions[0].mode == "default" }
        #expect(store.sessions[0].mode == "default")
        #expect(made[0].modes == ["default"], "the transport's next run leaves plan mode too")
        #expect(held.approvedPlans.isEmpty, "said once")
        store.close(a)
    }
}

/// On the real queue: allowing a held `ExitPlanMode` says its session's plan was approved.
extension HeldReplyTests {
    @Test func allowingAPlanSaysItsSessionsPlanWasApproved() async throws {
        HookServer.shared.releaseAllHeldReplies()
        HookServer.shared.held.approvedPlans = []
        let answers = Answers()
        let token = try #require(HookServer.shared.processPermissionRequest(
            reply: .stream(HookServer.StreamReply { answers.add($0) }),
            payload: ["session_id": "plan-q", "tool_name": "ExitPlanMode", "tool_input": ["plan": PlanApprovalTests.plan]]))
        #expect(HookServer.shared.held.approvals.first?.plan == PlanApprovalTests.plan)
        HookServer.shared.decide(.deny, for: token, message: "Why 120 s?")
        #expect(answers.all.last?.contains("Why 120 s?") == true, "the review reaches Claude as the deny's words")
        #expect(HookServer.shared.held.approvedPlans.isEmpty, "a denied plan is still a plan")
        let again = try #require(HookServer.shared.processPermissionRequest(
            reply: .stream(HookServer.StreamReply { answers.add($0) }),
            payload: ["session_id": "plan-q", "tool_name": "ExitPlanMode", "tool_input": ["plan": PlanApprovalTests.plan]]))
        HookServer.shared.decide(.allow, for: again)
        #expect(HookServer.shared.held.approvedPlans == ["plan-q"])
        HookServer.shared.held.approvedPlans = []
        HookServer.shared.releaseAllHeldReplies()
        IslandState.shared.pendingApproval = nil
    }

    final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var bodies: [String] = []
        func add(_ s: String) { lock.withLock { bodies.append(s) } }
        var all: [String] { lock.withLock { bodies } }
    }
}
