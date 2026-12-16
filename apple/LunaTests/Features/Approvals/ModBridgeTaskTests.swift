import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The socket's ticket routes: what a harness may ask, and how Luna answers.
struct ModBridgeTaskTests {
    @Test func ticketRoutesParse() {
        #expect(ModBridge.route(method: "GET", path: "/v1/tasks/LUNA-1") == .task(id: "LUNA-1", action: .read))
        #expect(ModBridge.route(method: "POST", path: "/v1/tasks/abc/comment") == .task(id: "abc", action: .comment))
        #expect(ModBridge.route(method: "POST", path: "/v1/tasks/abc/status") == .task(id: "abc", action: .status))
        #expect(ModBridge.route(method: "POST", path: "/v1/tasks/abc/check") == .task(id: "abc", action: .check))
        #expect(ModBridge.route(method: "POST", path: "/v1/tasks/abc/approve") == .notFound, "nothing approves")
        #expect(ModBridge.route(method: "POST", path: "/v1/tasks/abc/read") == .notFound)
        #expect(ModBridge.route(method: "POST", path: "/v1/tasks/") == .notFound)
        #expect(ModBridge.route(method: "POST", path: "/v1/event") == .event, "the old routes are as they were")
        #expect(ModBridge.route(method: "GET", path: "/v1/sessions/s1/commands") == .commands(sessionId: "s1"))
    }

    @Test func reportsReadTheirFields() {
        #expect(ModBridge.taskReport(.comment, payload: ["body": "hi"]) == .comment("hi"))
        #expect(ModBridge.taskReport(.comment, payload: [:]) == nil)
        #expect(ModBridge.taskReport(.status, payload: ["state": "waitingOnYou", "reason": "QA", "phase": "qa"]) == .status(.waitingOnYou, reason: "QA", phase: "qa"))
        #expect(ModBridge.taskReport(.status, payload: ["state": "approved"]) == nil, "only the states there are")
        #expect(ModBridge.taskReport(.check, payload: ["index": 2]) == .check(2, done: true))
        #expect(ModBridge.taskReport(.check, payload: ["index": 2, "done": false]) == .check(2, done: false))
        #expect(ModBridge.taskReport(.read, payload: [:]) == nil)
    }

    @Test @MainActor func anUnknownTokenIsRefused() {
        let luna = try! LunaStore(mode: .local(.testHost), inMemory: true)
        let store = BoardStore(folders: ProjectFolders(defaults: nil))
        let runs = RunController(store: { store }, sessions: AgentSessionStore(makeTransport: { _, _, _, _, _ in FakeTransport() }),
                                 catalog: HarnessCatalog(pluginsFile: URL(fileURLWithPath: "/nonexistent")))
        let (status, body) = HookServer.answerTask(id: "LUNA-1", action: .comment, token: "nope", payload: ["body": "x"], runs: runs)
        #expect(status == 403 && body.contains("wasn't started for a ticket"))
        let (bad, _) = HookServer.answerTask(id: "LUNA-1", action: .status, token: "nope", payload: ["state": "nope"], runs: runs)
        #expect(bad == 400)
    }
}
