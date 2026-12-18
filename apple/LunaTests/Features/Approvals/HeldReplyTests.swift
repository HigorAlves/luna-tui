import Testing
import Foundation
import Darwin
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A PermissionRequest is the one hook Claude Code waits on, so every way it
/// can be held, answered, queued or released is pinned here against a real
/// socket pair: one end is the mod's connection, the other is what HookServer
/// writes its HTTP response to.
@MainActor
@Suite(.serialized, .tags(.process))
struct HeldReplyTests {

    /// A connected pair: HookServer writes to `server`, the test reads `client`.
    private func pair() -> (server: Int32, client: Int32) {
        var fds: [Int32] = [0, 0]
        socketpair(AF_UNIX, SOCK_STREAM, 0, &fds)
        return (fds[0], fds[1])
    }

    /// What arrived on `fd` within `timeout`, or nil if nothing did.
    private func read(_ fd: Int32, timeout: TimeInterval = 1) async -> String? {
        let deadline = Date().addingTimeInterval(timeout)
        var buf = [UInt8](repeating: 0, count: 65536)
        while Date() < deadline {
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if poll(&p, 1, 0) > 0 {
                let n = recv(fd, &buf, buf.count, 0)
                return n > 0 ? String(decoding: buf[0..<n], as: UTF8.self) : nil
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    private func reset() {
        HookServer.shared.releaseAllHeldReplies()
        IslandState.shared.tasks.removeAll { $0.id.hasPrefix("claude_") }
        IslandState.shared.pendingQuestion = nil
        IslandState.shared.pendingApproval = nil
    }

    private func approval(_ session: String, command: String = "npm test") -> [String: Any] {
        ["hook_event_name": "PermissionRequest", "session_id": session, "cwd": "/tmp/demo",
         "tool_name": "Bash", "tool_input": ["command": command]]
    }

    private func question(_ session: String, _ texts: [String]) -> [String: Any] {
        ["hook_event_name": "PermissionRequest", "session_id": session, "cwd": "/tmp/demo",
         "tool_name": "AskUserQuestion",
         "tool_input": ["questions": texts.map { ["question": $0, "header": "H",
                                                  "options": [["label": "Yes"], ["label": "No"]]] }]]
    }

    // MARK: - Questions

    /// A question someone can answer opens the Inbox on its card, not the
    /// session view, and leaves it once answered (docs/design/island/island-redesign.html).
    @Test func anAnswerableQuestionOpensTheInbox() async {
        reset()
        let (server, client) = pair()
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: server), payload: question("s1", ["Ship it?"]))
        #expect(IslandState.shared.view == .inbox)
        #expect(IslandState.shared.pendingQuestion?.answerable == true)
        HookServer.shared.answerQuestion("Yes")
        _ = await read(client)
        #expect(IslandState.shared.pendingQuestion == nil)
        close(client)
    }

    /// Claude Code sends a `permission_prompt` Notification a few seconds after
    /// it starts waiting. That used to clear the question from the notch while
    /// the hook stayed held, so the answer had nowhere to go and the session
    /// hung for two minutes.
    @Test func aNotificationDoesNotStrandTheQuestion() async {
        reset()
        let (server, client) = pair()
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: server), payload: question("s1", ["Ship it?"]))
        HookServer.shared.processEvent(name: "Notification",
            payload: ["hook_event_name": "Notification", "session_id": "s1", "cwd": "/tmp/demo",
                      "message": "Claude needs your permission", "notification_type": "permission_prompt"])
        #expect(IslandState.shared.pendingQuestion?.question == "Ship it?")

        HookServer.shared.answerQuestion("Yes")
        let reply = await read(client)
        #expect(reply?.contains(#""Ship it?":"Yes""#) == true, "got \(reply ?? "nothing")")
        close(client)
    }

    /// While the hook is held the session's main loop is waiting on us, so a
    /// tool event from the same session is a subagent's — not a sign the
    /// question was answered elsewhere.
    @Test func aSubagentsToolCallKeepsTheQuestion() async {
        reset()
        let (server, client) = pair()
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: server), payload: question("s1", ["Ship it?"]))
        HookServer.shared.processEvent(name: "PostToolUse",
            payload: ["hook_event_name": "PostToolUse", "session_id": "s1", "cwd": "/tmp/demo", "tool_name": "Read"])
        #expect(IslandState.shared.pendingQuestion?.question == "Ship it?")
        #expect(await read(client, timeout: 0.2) == nil)
        HookServer.shared.dismissQuestion()
        close(client)
    }

    /// An interrupted turn ends with Stop: whatever it was waiting on is gone,
    /// so the held hook is released rather than left on screen.
    @Test func aStoppedTurnReleasesItsHeldQuestion() async {
        reset()
        let (server, client) = pair()
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: server), payload: question("s1", ["Ship it?"]))
        HookServer.shared.processEvent(name: "Stop",
            payload: ["hook_event_name": "Stop", "session_id": "s1", "cwd": "/tmp/demo"])
        #expect(IslandState.shared.pendingQuestion == nil)
        #expect(await read(client)?.hasSuffix("\r\n\r\n{}") == true, "no decision")
        close(client)
    }

    // MARK: - Answered in the terminal

    /// The terminal shows the same request while the notch does, and its
    /// answer does not end the mod's hook. The mod says so
    /// (`/v1/permission/cancel`): the card goes, with nothing said on its
    /// connection but no decision, and the session works again.
    @Test func aRequestAnsweredInTheTerminalLeavesTheNotch() async {
        reset()
        let (server, client) = pair()
        var payload = approval("s1")
        payload["luna_request"] = "s1:1"
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: server), payload: payload)
        #expect(IslandState.shared.pendingApproval != nil)
        #expect(IslandState.shared.view == .inbox)

        HookServer.shared.cancelHeld(lunaRequest: "s1:other")
        #expect(IslandState.shared.pendingApproval != nil, "another request's id lets go of nothing")

        HookServer.shared.cancelHeld(lunaRequest: "s1:1")
        #expect(IslandState.shared.pendingApproval == nil)
        #expect(IslandState.shared.pendingApprovalCount == 0)
        #expect(IslandState.shared.view != .inbox, "the card does not stay up empty")
        #expect(IslandState.shared.tasks.first { $0.id == HookServer.taskId(forSession: "s1") }?.state == .working)
        #expect(await read(client)?.hasSuffix("\r\n\r\n{}") == true, "no decision")
        close(client)
    }

    @Test func aQuestionAnsweredInTheTerminalLeavesTheNotch() async {
        reset()
        let (server, client) = pair()
        var payload = question("s1", ["Ship it?"])
        payload["luna_request"] = "s1:2"
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: server), payload: payload)
        #expect(IslandState.shared.view == .inbox)
        HookServer.shared.cancelHeld(lunaRequest: "s1:2")
        #expect(IslandState.shared.pendingQuestion == nil)
        #expect(IslandState.shared.view != .inbox)
        _ = await read(client)
        close(client)
    }

    /// The next request in the queue takes the card's place.
    @Test func theNextRequestTakesTheCardsPlace() async {
        reset()
        let (s1, c1) = pair(), (s2, c2) = pair()
        var first = approval("s1", command: "rm -rf build"); first["luna_request"] = "s1:1"
        var second = approval("s2", command: "npm test"); second["luna_request"] = "s2:1"
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: s1), payload: first)
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: s2), payload: second)
        HookServer.shared.cancelHeld(lunaRequest: "s1:1")
        #expect(IslandState.shared.pendingApproval?.command == "npm test")
        #expect(IslandState.shared.view == .inbox)
        HookServer.shared.releaseAllHeldReplies()
        close(c1); close(c2)
    }

    /// The release that has always been there (a Stop) puts an empty card
    /// away too, rather than leaving the island open on nothing.
    @Test func aStopPutsTheEmptyCardAway() async {
        reset()
        let (server, client) = pair()
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: server), payload: approval("s1"))
        HookServer.shared.processEvent(name: "Stop", payload: ["hook_event_name": "Stop", "session_id": "s1", "cwd": "/tmp/demo"])
        #expect(IslandState.shared.view != .inbox)
        _ = await read(client)
        close(client)
    }

    /// AskUserQuestion carries several questions. Each is answered in turn
    /// and the session gets all the answers at once.
    @Test func severalQuestionsAreAnsweredInTurn() async {
        reset()
        let (server, client) = pair()
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: server),
                                                   payload: question("s1", ["First?", "Second?"]))
        #expect(IslandState.shared.pendingQuestion?.question == "First?")
        #expect(IslandState.shared.pendingQuestion?.progress == "1 of 2")

        HookServer.shared.answerQuestion("Yes")
        #expect(IslandState.shared.pendingQuestion?.question == "Second?")
        #expect(await read(client, timeout: 0.2) == nil, "nothing is sent until every question is answered")

        HookServer.shared.answerQuestion("No")
        let reply = await read(client)
        #expect(reply?.contains(#""First?":"Yes""#) == true)
        #expect(reply?.contains(#""Second?":"No""#) == true)
        #expect(IslandState.shared.pendingQuestion == nil)
        close(client)
    }

    /// Two sessions asking at once: the second waits its turn instead of being
    /// pushed back to its terminal.
    @Test func questionsFromTwoSessionsQueue() async {
        reset()
        let (s1, c1) = pair(), (s2, c2) = pair()
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: s1), payload: question("s1", ["One?"]))
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: s2), payload: question("s2", ["Two?"]))
        #expect(IslandState.shared.pendingQuestion?.question == "One?")
        #expect(await read(c2, timeout: 0.2) == nil, "the second session is not bumped")

        HookServer.shared.answerQuestion("Yes")
        #expect(await read(c1)?.contains("One?") == true)
        #expect(IslandState.shared.pendingQuestion?.question == "Two?")
        close(c1); close(c2)
    }

    /// The mod returns the reply from `classic.PermissionRequest` as is, so it
    /// is the `decision` shape, in an HTTP response.
    @Test func theAnswerGoesBackAsADecision() async {
        reset()
        let (server, client) = pair()
        let payload = question("m1", ["Ship it?"])
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: server), payload: payload)
        HookServer.shared.answerQuestion("Yes")
        let reply = await read(client)
        #expect(reply?.hasPrefix("HTTP/1.1 200 OK") == true)
        #expect(reply?.contains(#""decision":{"#) == true)
        #expect(reply?.contains(#""Ship it?":"Yes""#) == true)
        close(client)
    }

    // MARK: - Approvals

    @Test func approvalsFromTwoSessionsQueue() async {
        reset()
        let (s1, c1) = pair(), (s2, c2) = pair()
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: s1), payload: approval("s1", command: "rm a"))
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: s2), payload: approval("s2", command: "rm b"))
        #expect(IslandState.shared.pendingApproval?.command == "rm a")
        #expect(IslandState.shared.pendingApprovalCount == 2)
        #expect(await read(c2, timeout: 0.2) == nil, "the second request is not bumped to its terminal")

        HookServer.shared.decide(.allow)
        #expect(await read(c1)?.hasSuffix(#"{"decision":{"behavior":"allow"}}"#) == true)
        #expect(IslandState.shared.pendingApproval?.command == "rm b")

        HookServer.shared.decide(.deny)
        #expect(await read(c2)?.contains(#""behavior":"deny""#) == true)
        #expect(IslandState.shared.pendingApproval == nil)
        close(c1); close(c2)
    }

    /// A click answers the request the user was looking at. If the head
    /// changed under the pointer — expired, released, answered elsewhere —
    /// the click must not land on whatever replaced it.
    @Test func aClickOnARequestThatLeftAnswersNothing() async {
        reset()
        let (s1, c1) = pair(), (s2, c2) = pair()
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: s1), payload: approval("s1", command: "ls"))
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: s2), payload: approval("s2", command: "rm -rf build"))
        let shown = IslandState.shared.pendingApproval!.id

        // s1's turn ends: its request is released and s2's takes the screen.
        HookServer.shared.processEvent(name: "Stop", payload: ["hook_event_name": "Stop", "session_id": "s1", "cwd": "/tmp/demo"])
        HookServer.shared.decide(.allow, for: shown)

        #expect(await read(c2, timeout: 0.2) == nil, "rm -rf build was never on screen when Allow was clicked")
        #expect(IslandState.shared.pendingApproval?.command == "rm -rf build")
        HookServer.shared.decide(.deny, for: IslandState.shared.pendingApproval!.id)
        close(c1); close(c2)
    }

    @Test func anAnswerForAQuestionThatLeftIsIgnored() async {
        reset()
        let (s1, c1) = pair(), (s2, c2) = pair()
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: s1), payload: question("s1", ["One?"]))
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: s2), payload: question("s2", ["Two?"]))
        let shown = IslandState.shared.pendingQuestion!.id
        HookServer.shared.processEvent(name: "Stop", payload: ["hook_event_name": "Stop", "session_id": "s1", "cwd": "/tmp/demo"])
        HookServer.shared.answerQuestion("Yes", for: shown)
        #expect(await read(c2, timeout: 0.2) == nil)
        #expect(IslandState.shared.pendingQuestion?.question == "Two?")
        HookServer.shared.dismissQuestion()
        close(c1); close(c2)
    }

    /// The window shows each session its own waiting card, so a click there
    /// answers a request further back in the line where it waits; the one on
    /// the notch stays, and the queue as the window reads it follows.
    @Test func aRequestFurtherBackIsAnsweredWhereItWaits() async {
        reset()
        let (s1, c1) = pair(), (s2, c2) = pair()
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: s1), payload: approval("s1", command: "ls"))
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: s2), payload: approval("s2", command: "rm b"))
        #expect(HookServer.shared.held.approvals.map(\.command) == ["ls", "rm b"])
        let behind = HookServer.shared.held.approvals[1].id
        HookServer.shared.decide(.deny, for: behind)
        #expect(await read(c2)?.contains(#""behavior":"deny""#) == true)
        #expect(await read(c1, timeout: 0.2) == nil, "the head was not answered")
        #expect(IslandState.shared.pendingApproval?.command == "ls")
        #expect(HookServer.shared.held.approvals.map(\.command) == ["ls"])
        HookServer.shared.decide(.deny)
        close(c1); close(c2)
    }

    @Test func aQuestionFurtherBackIsAnsweredWhereItWaits() async {
        reset()
        let (s1, c1) = pair(), (s2, c2) = pair()
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: s1), payload: question("s1", ["One?"]))
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: s2), payload: question("s2", ["Two?", "Three?"]))
        let behind = HookServer.shared.held.questions[1].id
        HookServer.shared.answerQuestion("Yes", for: behind)
        #expect(HookServer.shared.held.questions[1].question == "Three?", "its next question, still in its place")
        HookServer.shared.answerQuestion("No", for: behind)
        #expect(await read(c2)?.contains("Three?") == true)
        #expect(IslandState.shared.pendingQuestion?.question == "One?", "the notch's question stays")
        #expect(HookServer.shared.held.questions.count == 1)
        HookServer.shared.dismissQuestion()
        close(c1); close(c2)
    }

    /// A pruned session's terminal is gone; whatever it held goes with it.
    @Test func pruningASessionReleasesWhatItHeld() async {
        reset()
        let (server, client) = pair()
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: server), payload: approval("m1"))
        _ = HookServer.shared.commands.take(for: "m1", timeout: 0)   // it polled once
        HookServer.pruneStaleSessions(now: Date().addingTimeInterval(HookServer.heartbeatTimeout + 1))
        #expect(IslandState.shared.pendingApproval == nil)
        #expect(await read(client)?.hasSuffix("{}") == true)
        close(client)
    }

    /// The approval names the pill of the session that asked.
    @Test func answeringResetsTheAskingSessionsPill() {
        reset()
        let (server, client) = pair()
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: server), payload: approval("s1"))
        let id = HookServer.taskId(forSession: "s1")
        #expect(IslandState.shared.tasks.first { $0.id == id }?.state == .approval)
        HookServer.shared.decide(.allow)
        #expect(IslandState.shared.tasks.first { $0.id == id }?.state == .working)
        close(client)
    }

    /// An Edit has no command; the notch should still say what it touches.
    @Test func anApprovalDescribesToolsWithoutACommand() {
        reset()
        let (server, client) = pair()
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: server), payload: [
            "hook_event_name": "PermissionRequest", "session_id": "s1", "cwd": "/tmp/demo",
            "tool_name": "Edit", "tool_input": ["file_path": "/tmp/demo/Invoice.swift"]])
        #expect(IslandState.shared.pendingApproval?.command.contains("Invoice.swift") == true,
                "got \(IslandState.shared.pendingApproval?.command ?? "nil")")
        HookServer.shared.decide(.deny)
        close(client)
    }

    // MARK: - A request that cannot be read

    /// A body that does not parse reaches the server as an empty payload. It
    /// used to be held like any other: a "Tool" approval for a session called
    /// "unknown", on screen for 115 s with nothing to decide on.
    @Test func aRequestThatSaysNothingIsAnsweredAtOnceWithNoDecision() async {
        reset()
        let (server, client) = pair()
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: server), payload: [:])

        #expect(await read(client)?.hasSuffix("\r\n\r\n{}") == true, "no decision: the terminal asks")
        #expect(IslandState.shared.pendingApproval == nil)
        #expect(IslandState.shared.pendingApprovalCount == 0)
        #expect(IslandState.shared.tasks.contains { $0.id == HookServer.taskId(forSession: "unknown") } == false,
                "nor does it leave a session behind")
        close(client)
    }

    /// Only a request with nothing readable in it is let go. One that names
    /// its tool or its session waits for a click like any other.
    @Test func aRequestThatSaysSomethingIsStillHeld() async {
        #expect(HookServer.isReadablePermission([:]) == false)
        #expect(HookServer.isReadablePermission(["cwd": "/tmp/demo"]) == false)
        #expect(HookServer.isReadablePermission(["session_id": "", "tool_name": ""]) == false)
        #expect(HookServer.isReadablePermission(["tool_name": "Bash"]))
        #expect(HookServer.isReadablePermission(["session_id": "s1"]))

        reset()
        let (server, client) = pair()
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: server), payload: ["tool_name": "Bash"])
        #expect(IslandState.shared.pendingApprovalCount == 1)
        #expect(await read(client, timeout: 0.2) == nil, "it waits for its click")
        HookServer.shared.decide(.deny)
        close(client)
    }

    /// It waits behind nothing and bumps nothing: a request already held
    /// keeps the screen.
    @Test func anUnreadableRequestLeavesTheHeldOnesAlone() async {
        reset()
        let (s1, c1) = pair(), (s2, c2) = pair()
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: s1), payload: approval("s1", command: "rm a"))
        HookServer.shared.processPermissionRequest(reply: HookServer.HeldReply(fd: s2), payload: [:])

        #expect(await read(c2)?.hasSuffix("\r\n\r\n{}") == true)
        #expect(IslandState.shared.pendingApproval?.command == "rm a")
        #expect(IslandState.shared.pendingApprovalCount == 1)
        #expect(await read(c1, timeout: 0.2) == nil, "the held request is not answered to make room")
        HookServer.shared.decide(.deny)
        close(c1); close(c2)
    }
}

/// Pieces of the routing that are not about held replies.
@MainActor
@Suite(.serialized, .tags(.ui))
struct HookEventDetailTests {

    /// `Stop` carries the reply as `last_assistant_message`; there is no `message`.
    @Test func stopShowsTheLastAssistantMessage() {
        IslandState.shared.tasks.removeAll { $0.id.hasPrefix("claude_") }
        HookServer.shared.processEvent(name: "Stop", payload: [
            "hook_event_name": "Stop", "session_id": "s1", "cwd": "/tmp/demo",
            "last_assistant_message": "All 42 tests pass."])
        let task = IslandState.shared.tasks.first { $0.id == HookServer.taskId(forSession: "s1") }
        #expect(task?.steps.last == "All 42 tests pass.")
    }

    /// Only Luna's own relay is Luna's: a user hook that merely has "luna" in
    /// its path must survive install and uninstall.
    @Test func onlyTheRelayIsOurs() {
        #expect(HookServer.isOwnHookCommand(#""/Users/a/Library/Application Support/Luna/luna-hook""#))
        #expect(HookServer.isOwnHookCommand(#"/bin/sh "/Users/a/.claude/luna/luna-hook""#))
        #expect(!HookServer.isOwnHookCommand("/Users/a/bin/lunar-lander.sh"))
        #expect(!HookServer.isOwnHookCommand("~/scripts/luna-notes.py"))
        #expect(!HookServer.isOwnHookCommand(nil))
    }
}

/// Luna used to wire luna-hook into settings.json; now it only takes it out.
struct LegacyHookCleanupTests {
    private let settings: [String: Any] = [
        "model": "opus",
        "hooks": [
            "Stop": [["hooks": [["type": "command", "command": #""/x/Luna/luna-hook""#]]]],
            "PreToolUse": [
                ["hooks": [["type": "command", "command": #""/x/Luna/luna-hook""#]]],
                ["matcher": "Bash", "hooks": [["type": "command", "command": "/x/guard.sh"]]],
            ],
        ],
    ]

    @Test func theEventsStillRunningTheRelayAreListed() {
        #expect(HookServer.legacyHookEvents(in: settings) == ["PreToolUse", "Stop"])
        #expect(HookServer.legacyHookEvents(in: ["hooks": ["Stop": [["hooks": [["command": "/x/other.sh"]]]]]]).isEmpty)
        #expect(HookServer.legacyHookEvents(in: [:]).isEmpty)
    }

    /// Only Luna's entries go; a user's own hooks and settings stay.
    @Test func removalKeepsEverythingElse() {
        let cleaned = HookServer.removingLegacyHooks(from: settings)
        #expect(cleaned["model"] as? String == "opus")
        let hooks = cleaned["hooks"] as? [String: Any]
        #expect(hooks?["Stop"] == nil, "an event left with no hooks is dropped")
        let pre = hooks?["PreToolUse"] as? [[String: Any]]
        #expect(pre?.count == 1)
        #expect(pre?.first?["matcher"] as? String == "Bash")
    }

    @Test func removingTheLastHookDropsTheHooksKey() {
        let only: [String: Any] = ["hooks": ["Stop": [["hooks": [["command": "/x/Luna/luna-hook"]]]]]]
        #expect(HookServer.removingLegacyHooks(from: only)["hooks"] == nil)
    }

    @Test func removalBacksUpAndDeletesOnlyWhatIsOurs() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("luna"), withIntermediateDirectories: true)
        let settingsURL = dir.appendingPathComponent("settings.json")
        try JSONSerialization.data(withJSONObject: settings).write(to: settingsURL)
        try Data("#!/bin/sh".utf8).write(to: dir.appendingPathComponent("luna/luna-hook"))

        // Never the default scripts: one of them is the real ~/Library one.
        try HookServer.removeLegacyHooks(claudeDirectory: dir,
                                         scripts: [dir.appendingPathComponent("luna/luna-hook")])

        #expect(HookServer.legacyHookEvents(claudeDirectory: dir).isEmpty)
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("settings.json.bak-") }
        #expect(backups.count == 1)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("luna/luna-hook").path))
        try? FileManager.default.removeItem(at: dir)
    }
}
