import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
import LunaRuntime
@testable import BuddyEngine

/// `luna.sock` speaks HTTP/1.1 to the `luna` Claude Code mod, which reaches it
/// through `$.http.fetch(url, { socketPath })`.
struct HTTPMessageTests {

    private func bytes(_ s: String) -> Data { Data(s.utf8) }

    @Test func aCompletePostIsParsedWithItsBody() throws {
        let raw = "POST /v1/event HTTP/1.1\r\nHost: luna\r\nContent-Type: application/json\r\nContent-Length: 7\r\n\r\n{\"a\":1}"
        guard case .complete(let req) = HTTPRequest.parse(bytes(raw)) else {
            Issue.record("expected a complete request"); return
        }
        #expect(req.method == "POST")
        #expect(req.path == "/v1/event")
        #expect(req.headers["content-type"] == "application/json", "header names are lower-cased")
        #expect(String(decoding: req.body, as: UTF8.self) == "{\"a\":1}")
    }

    @Test func aGetWithoutBodyIsComplete() {
        let raw = "GET /v1/sessions/abc/commands HTTP/1.1\r\nHost: luna\r\n\r\n"
        guard case .complete(let req) = HTTPRequest.parse(bytes(raw)) else {
            Issue.record("expected a complete request"); return
        }
        #expect(req.method == "GET")
        #expect(req.body.isEmpty)
    }

    /// The body can arrive in a later `recv` than the headers.
    @Test func aShortBodyIsIncomplete() {
        let raw = "POST /v1/event HTTP/1.1\r\nContent-Length: 10\r\n\r\n{\"a\""
        #expect(HTTPRequest.parse(bytes(raw)) == .incomplete)
    }

    @Test func headersWithoutTheirBlankLineAreIncomplete() {
        #expect(HTTPRequest.parse(bytes("POST /v1/event HTTP/1.1\r\nHost: lu")) == .incomplete)
    }

    /// `prefix(-1)` traps: a negative length must not take the app down.
    @Test func aNegativeLengthIsInvalid() {
        #expect(HTTPRequest.parse(bytes("POST /v1/event HTTP/1.1\r\nContent-Length: -1\r\n\r\n")) == .invalid)
    }

    @Test func aGarbageRequestLineIsInvalid() {
        #expect(HTTPRequest.parse(bytes("nonsense\r\n\r\n")) == .invalid)
    }

    @Test func theResponseCarriesItsLengthAndClosesTheConnection() {
        let text = String(decoding: HTTPRequest.response(status: 200, body: "{}"), as: UTF8.self)
        #expect(text.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(text.contains("Content-Length: 2\r\n"))
        #expect(text.contains("Connection: close\r\n"))
        #expect(text.hasSuffix("\r\n\r\n{}"))
    }

    /// The retired luna-hook opened with a JSON line; it is answered at once.
    @Test func onlyAnOpeningBraceIsTheRetiredRelay() {
        #expect(HookServer.isLegacyRelay(firstByte: UInt8(ascii: "{")))
        #expect(!HookServer.isLegacyRelay(firstByte: UInt8(ascii: "P")))
        #expect(!HookServer.isLegacyRelay(firstByte: UInt8(ascii: "G")))
    }
}

struct ModBridgeRouteTests {

    @Test func theThreeEndpointsAreRouted() {
        #expect(ModBridge.route(method: "POST", path: "/v1/event") == .event)
        #expect(ModBridge.route(method: "POST", path: "/v1/permission") == .permission)
        #expect(ModBridge.route(method: "POST", path: "/v1/permission/cancel") == .cancelPermission)
        #expect(ModBridge.route(method: "GET", path: "/v1/sessions/ea3a-b289/commands") == .commands(sessionId: "ea3a-b289"))
    }

    @Test func anythingElseIsNotFound() {
        #expect(ModBridge.route(method: "GET", path: "/v1/event") == .notFound)
        #expect(ModBridge.route(method: "POST", path: "/v1/sessions/x/commands") == .notFound)
        #expect(ModBridge.route(method: "GET", path: "/v1/sessions//commands") == .notFound)
        #expect(ModBridge.route(method: "GET", path: "/") == .notFound)
    }
}

/// What the mod returns from `classic.PermissionRequest` is exactly this
/// object, so it has to be the classic hook's `decision` shape — the same one
/// `luna-hook` prints inside `hookSpecificOutput`.
struct ModBridgeReplyTests {

    private func json(_ object: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
        return String(decoding: data, as: UTF8.self)
    }

    @Test func allowIsABareAllow() {
        #expect(json(ModBridge.permissionReply(decision: "allow", payload: [:]))
                == #"{"decision":{"behavior":"allow"}}"#)
    }

    @Test func alwaysPersistsClaudeCodesOwnSuggestions() {
        let suggestions: [[String: Any]] = [["type": "addRules", "behavior": "allow"]]
        let reply = ModBridge.permissionReply(decision: "always",
                                              payload: ["permission_suggestions": suggestions])
        #expect(json(reply) == #"{"decision":{"behavior":"allow","updatedPermissions":[{"behavior":"allow","type":"addRules"}]}}"#)
    }

    @Test func denyTellsClaudeWhere() {
        #expect(json(ModBridge.permissionReply(decision: "deny", payload: [:]))
                == #"{"decision":{"behavior":"deny","message":"Denied from Luna"}}"#)
    }

    /// No decision: the mod calls `next(e)` and the terminal asks as usual.
    @Test func askAndUnknownAreNoDecision() {
        #expect(ModBridge.permissionReply(decision: "ask", payload: [:]).isEmpty)
        #expect(ModBridge.permissionReply(decision: "", payload: [:]).isEmpty)
    }

    @Test func anAnswerRewritesTheToolInput() {
        let input: [String: Any] = ["questions": [["question": "Which?"]]]
        let reply = ModBridge.questionReply(toolInput: input, answers: ["Which?": "Blue"])
        #expect(json(reply) == #"{"decision":{"behavior":"allow","updatedInput":{"answers":{"Which?":"Blue"},"questions":[{"question":"Which?"}]}}}"#)
    }
}

/// Commands travel from the notch to a session by long-poll: the mod asks,
/// and Luna answers when it has something or the wait runs out.
@Suite(.tags(.process))
struct ModCommandQueueTests {
    /// Claude Code waits for the mod's in-flight poll before it takes the next
    /// queued prompt (stream-json input, 2.1.287: 6–23 s with a 25 s hold,
    /// 20 ms with the mod off). The hold bounds that wait.
    @Test func thePollHoldIsShortSoTheNextTurnIsNotHeldBehindIt() {
        #expect(HookServer.pollTimeout <= 1)
    }


    @Test func aQueuedCommandIsTakenAtOnce() {
        let queue = ModCommandQueue()
        queue.enqueue(.submit("hello"), for: "s1")
        let taken = queue.take(for: "s1", timeout: 5)
        #expect(taken.map(\.kind) == [.submit])
        #expect(taken.first?.text == "hello")
        #expect(queue.take(for: "s1", timeout: 0).isEmpty, "a command is delivered once")
    }

    @Test func anotherSessionsCommandsStayQueued() {
        let queue = ModCommandQueue()
        queue.enqueue(.submit("for s2"), for: "s2")
        #expect(queue.take(for: "s1", timeout: 0).isEmpty)
        #expect(queue.take(for: "s2", timeout: 0).count == 1)
    }

    @Test func anEmptyWaitReturnsNothingAfterTheTimeout() {
        let queue = ModCommandQueue()
        let start = Date()
        #expect(queue.take(for: "s1", timeout: 0.2).isEmpty)
        #expect(Date().timeIntervalSince(start) >= 0.19)
    }

    @Test func aWaitingPollWakesWhenACommandArrives() async {
        let queue = ModCommandQueue()
        let waiter = Task.detached { queue.take(for: "s1", timeout: 5) }
        try? await Task.sleep(for: .milliseconds(100))
        let start = Date()
        queue.enqueue(.abort, for: "s1")
        let taken = await waiter.value
        #expect(taken.map(\.kind) == [.abort])
        #expect(Date().timeIntervalSince(start) < 2, "the poll must not sit out its whole timeout")
    }

    /// A command no poll took for a minute is not delivered late: a prompt
    /// typed for a mod that stopped listening would land long after.
    @Test func aCommandNoPollTookExpires() {
        let queue = ModCommandQueue()
        queue.enqueue(.submit("stale"), for: "s1", at: Date().addingTimeInterval(-ModCommandQueue.expiry - 1))
        queue.enqueue(.submit("fresh"), for: "s1")
        #expect(queue.take(for: "s1", timeout: 0).map(\.text) == ["fresh"])
        queue.enqueue(.submit("late"), for: "s2", at: Date().addingTimeInterval(-ModCommandQueue.expiry - 1))
        #expect(queue.take(for: "s2", timeout: 0).isEmpty)
    }

    /// The poll is the session's heartbeat.
    @Test func takingRecordsWhenTheSessionLastPolled() {
        let queue = ModCommandQueue()
        #expect(queue.lastPoll(for: "s1") == nil)
        _ = queue.take(for: "s1", timeout: 0)
        #expect(queue.lastPoll(for: "s1") != nil)
    }

    @Test func commandsEncodeForTheMod() throws {
        let data = try JSONEncoder().encode([ModCommand.submit("hi")])
        let object = try JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        #expect(object?.first?["kind"] as? String == "submit")
        #expect(object?.first?["text"] as? String == "hi")
        #expect((object?.first?["id"] as? String)?.isEmpty == false)
    }
}

/// Which sessions the notch can reach, and when a silent one is gone.
@MainActor
@Suite(.serialized, .tags(.ui))
struct SessionLifecycleTests {

    private func reset() {
        IslandState.shared.tasks.removeAll { $0.id.hasPrefix("claude_") }
        for id in ["m1", "m2", "gone"] { HookServer.shared.commands.forget(id) }
    }

    private func task(_ sessionId: String) -> AgentTask? {
        IslandState.shared.tasks.first { $0.id == HookServer.taskId(forSession: sessionId) }
    }

    private func event(_ name: String, _ session: String) {
        HookServer.shared.processEvent(name: name,
            payload: ["hook_event_name": name, "session_id": session, "cwd": "/tmp/demo"])
    }

    @Test func promptsGoOnlyToLiveSessions() {
        reset()
        event("UserPromptSubmit", "m1")
        HookServer.shared.send(.submit("hello"), to: "m1")
        HookServer.shared.send(.submit("hello"), to: "gone")
        #expect(HookServer.shared.commands.take(for: "m1", timeout: 0).map(\.text) == ["hello"])
        #expect(HookServer.shared.commands.take(for: "gone", timeout: 0).isEmpty)
    }

    /// A session that ends forgets what was queued for it.
    @Test func endingASessionDropsItsCommands() {
        reset()
        event("UserPromptSubmit", "m1")
        HookServer.shared.send(.submit("late"), to: "m1")
        event("SessionEnd", "m1")
        #expect(HookServer.shared.commands.take(for: "m1", timeout: 0).isEmpty)
    }

    /// A session that polled and went quiet is gone, long before the
    /// 30-minute sweep — closing a terminal window sends no SessionEnd.
    @Test func aSessionThatStopsPollingIsPruned() {
        reset()
        event("UserPromptSubmit", "m1")
        _ = HookServer.shared.commands.take(for: "m1", timeout: 0)
        // What a session gathers while it lives; SessionEnd takes it away.
        IslandState.shared.conversations["m1"] = [
            ConversationMessage(id: "u1", role: .user, text: "hello", timestamp: Date()),
        ]
        SessionGitContext.shared.setContext(.init(repository: "someone/demo", branch: "main"), forSession: "m1")

        HookServer.pruneStaleSessions(now: Date().addingTimeInterval(HookServer.heartbeatTimeout + 1))
        #expect(task("m1") == nil)
        #expect(IslandState.shared.conversations["m1"] == nil, "a pruned session must not leave its conversation behind")
        #expect(SessionGitContext.shared.contexts["m1"] == nil, "nor its repository and branch")
    }

    /// One whose poll never got through is judged by its events instead.
    @Test func aSessionThatNeverPolledGetsTheLongerGrace() {
        reset()
        event("UserPromptSubmit", "m2")
        HookServer.pruneStaleSessions(now: Date().addingTimeInterval(HookServer.heartbeatTimeout + 1))
        #expect(task("m2") != nil)
    }
}

/// A Unix socket path has 104 bytes on macOS, terminator included. Past that,
/// connect() refuses it and bind() used to truncate it silently.
struct SocketPathTests {

    /// macOS caps account names at 32 characters.
    private let longHome = "/Users/" + String(repeating: "a", count: 32)

    @Test func bothBuildsFitAUnixSocketPath() {
        #expect(HookServer.directSocketPath(home: longHome).utf8.count < 104)
        #expect(HookServer.appStoreSocketPath(home: longHome).utf8.count < 104)
    }

    /// The relay and the mod compute the same path on their own; pin it.
    @Test func theAppStoreSocketSitsAtTheContainerRoot() {
        #expect(HookServer.appStoreSocketPath(home: "/Users/a")
                == "/Users/a/Library/Containers/dev.higoralves.LunaAppStore/Data/luna.sock")
    }

    @Test func aPathTooLongIsRefusedRatherThanTruncated() {
        #expect(HookServer.fitsSocketPath("/tmp/" + String(repeating: "x", count: 98)) == true)
        #expect(HookServer.fitsSocketPath("/tmp/" + String(repeating: "x", count: 99)) == false)
    }
}

/// What only the mod can report: figures Claude Code measures itself, and
/// messages Claude sends to the notch on purpose.
@MainActor
@Suite(.serialized, .tags(.ui))
struct ModEventTests {

    private func reset() {
        IslandState.shared.tasks.removeAll { $0.id.hasPrefix("claude_") }
        IslandState.shared.rateLimits = []
    }

    private func task(_ sessionId: String) -> AgentTask? {
        IslandState.shared.tasks.first { $0.id == HookServer.taskId(forSession: sessionId) }
    }

    private func send(_ event: String, _ fields: [String: Any], session: String = "m1") {
        var payload = fields
        payload["hook_event_name"] = event
        payload["session_id"] = session
        payload["cwd"] = "/tmp/demo"
        HookServer.shared.processEvent(name: event, payload: payload)
    }

    @Test func measureFillsTheSessionsContextAndCost() {
        reset()
        send("LunaMeasure", ["context": ["tokens": 52708, "window": 1_000_000, "percent": 5],
                             "cost": ["usd": 0.29]])
        #expect(task("m1")?.context == ContextUsage(tokens: 52708, window: 1_000_000, percent: 5))
        #expect(task("m1")?.costUSD == 0.29)
    }

    /// Rate limits belong to the account, not to one session.
    @Test func measureFillsTheAccountsRateLimits() {
        reset()
        send("LunaMeasure", ["rateLimits": [
            ["kind": "five_hour", "percentUsed": 34, "resetsAt": "2026-10-02T17:20:00.000Z"],
            ["kind": "seven_day", "percentUsed": 17, "resetsAt": "2026-10-06T06:00:00.000Z"]]])
        #expect(IslandState.shared.rateLimits.map(\.kind) == ["five_hour", "seven_day"])
        #expect(IslandState.shared.rateLimits.first?.percentUsed == 34)
        #expect(IslandState.shared.rateLimits.first?.resetsAt != nil)
        #expect(IslandState.shared.rateLimits.first?.label == "5h")
    }

    /// A window at 100 % means Claude Code is throttled until it resets.
    @Test func aFullWindowMarksTheSessionLimited() {
        reset()
        send("LunaMeasure", ["rateLimits": [["kind": "five_hour", "percentUsed": 100]]])
        #expect(task("m1")?.state == .ratelimit)
    }

    @Test func aTurnRecordsTheModelAndDuration() {
        reset()
        send("LunaTurn", ["durationMs": 5279, "usage": ["model": "claude-opus-5-5", "output_tokens": 233]])
        #expect(task("m1")?.model == "claude-opus-5-5")
        #expect(task("m1")?.lastTurnSeconds == 5)
    }

    @Test func notifyPutsClaudesMessageInTheNotch() {
        reset()
        send("LunaNotify", ["message": "Tests are green — ready for review."])
        #expect(task("m1")?.notice == "Tests are green — ready for review.")
        #expect(task("m1")?.steps.last == "Tests are green — ready for review.")
    }

    /// The notice belongs to the turn that sent it.
    @Test func aNewPromptClearsTheNotice() {
        reset()
        send("LunaNotify", ["message": "Done."])
        send("UserPromptSubmit", ["prompt": "next"])
        #expect(task("m1")?.notice == nil)
    }

    /// Every hook event carries the session's permission mode.
    @Test func thePermissionModeIsKept() {
        reset()
        send("UserPromptSubmit", ["prompt": "go", "permission_mode": "plan"])
        #expect(task("m1")?.permissionMode == "plan")
    }

    @Test func slashLunaActionsAreParsed() {
        #expect(ModBridge.action(from: ["action": "focus"]) == .focusStart)
        #expect(ModBridge.action(from: ["action": "stop"]) == .focusStop)
        #expect(ModBridge.action(from: ["action": "show"]) == .show)
        #expect(ModBridge.action(from: ["action": "launch-rockets"]) == nil)
        #expect(ModBridge.action(from: [:]) == nil)
    }
}

struct DisplayNameTests {
    @Test func modelIdsReadAsTheirMarketingName() {
        #expect(AgentTask.displayModel("claude-opus-5-5") == "Opus 5.5")
        #expect(AgentTask.displayModel("claude-sonnet-5-5-20260101") == "Sonnet 5.5")
        #expect(AgentTask.displayModel("claude-haiku-4-5-20251001") == "Haiku 4.5")
        #expect(AgentTask.displayModel("claude-fable-5-1") == "Fable 5.1")
        #expect(AgentTask.displayModel("some-other-model") == "some-other-model")
    }

    @Test func permissionModesReadAsWords() {
        #expect(AgentTask.displayMode("acceptEdits") == "Accept edits")
        #expect(AgentTask.displayMode("plan") == "Plan")
        #expect(AgentTask.displayMode("bypassPermissions") == "Bypass")
        #expect(AgentTask.displayMode("default") == nil, "the default mode is not worth a chip")
    }
}

/// A file dropped on the notch reaches the session as a path Claude can read.
struct AttachmentPromptTests {
    private let file = URL(fileURLWithPath: "/Users/a/Library/Application Support/Luna/inbox/spec.pdf")

    @Test func aPromptCarriesTheFilesPath() {
        #expect(ModCommand.prompt("Summarize it", attaching: file)
                == "Summarize it\n\nAttached from Luna: /Users/a/Library/Application Support/Luna/inbox/spec.pdf")
    }

    @Test func aFileAloneStillMakesAPrompt() {
        #expect(ModCommand.prompt("  ", attaching: file)
                == "Have a look at this file, shared from Luna: /Users/a/Library/Application Support/Luna/inbox/spec.pdf")
    }

    @Test func withoutAFileThePromptIsUnchanged() {
        #expect(ModCommand.prompt(" run the tests ", attaching: nil) == "run the tests")
    }
}

/// A dropped file goes to the session the user is most likely talking to.
@MainActor
@Suite(.serialized, .tags(.ui))
struct DropTargetTests {
    private func reset() { IslandState.shared.tasks.removeAll { $0.id.hasPrefix("claude_") } }

    private func session(_ id: String, busy: Bool = false) {
        let name = busy ? "PreToolUse" : "Stop"
        HookServer.shared.processEvent(name: name,
            payload: ["hook_event_name": name, "session_id": id, "cwd": "/tmp/\(id)"])
    }

    @Test func withNoSessionThereIsNoTarget() {
        reset()
        IslandState.shared.focusId = nil
        #expect(IslandState.shared.dropTargetSession == nil)
    }

    @Test func theFocusedSessionWins() {
        reset()
        session("a", busy: true)
        session("b")
        IslandState.shared.setFocus(HookServer.taskId(forSession: "b"))
        #expect(IslandState.shared.dropTargetSession?.id == HookServer.taskId(forSession: "b"))
    }
}
