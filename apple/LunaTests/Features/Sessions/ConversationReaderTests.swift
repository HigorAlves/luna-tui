import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A Claude Code transcript is mostly *not* conversation: tool results, system
/// turns, thinking blocks, injected instructions, slash-command echoes. Each
/// exclusion here is a real line shape observed in a live transcript, and
/// getting one wrong shows the user machinery instead of their conversation.
struct ConversationReaderTests {

    private func line(_ obj: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: obj), as: UTF8.self)
    }

    private func turn(type: String, uuid: String = "u1", content: Any,
                      isMeta: Bool? = nil, model: String? = nil) -> String {
        var message: [String: Any] = ["content": content]
        if let model { message["model"] = model }
        var root: [String: Any] = [
            "type": type, "uuid": uuid, "message": message,
            "timestamp": "2026-09-30T12:00:00.000Z",
        ]
        if let isMeta { root["isMeta"] = isMeta }
        return line(root)
    }

    // MARK: - What counts as conversation

    @Test func plainUserPromptIsATurn() throws {
        let m = try #require(ConversationReader.parse(turn(type: "user", content: "fix the chart")))
        #expect(m.role == .user)
        #expect(m.text == "fix the chart")
    }

    @Test func assistantTextIsATurn() throws {
        let m = try #require(ConversationReader.parse(
            turn(type: "assistant", content: [["type": "text", "text": "On it."]], model: "claude-opus-5")))
        #expect(m.role == .assistant)
        #expect(m.text == "On it.")
    }

    @Test func textBlocksAreJoined() throws {
        let m = try #require(ConversationReader.parse(turn(type: "assistant", content: [
            ["type": "text", "text": "First."],
            ["type": "text", "text": "Second."],
        ])))
        #expect(m.text == "First.\nSecond.")
    }

    @Test func imagesMarkTheTurnAsHavingAttachments() throws {
        let m = try #require(ConversationReader.parse(turn(type: "user", content: [
            ["type": "image", "source": ["data": "..."]],
            ["type": "text", "text": "what about this?"],
        ])))
        #expect(m.hasAttachments)
        #expect(m.text == "what about this?")
    }

    // MARK: - What must never appear

    @Test func injectedInstructionsAreNotTheUsersWords() {
        #expect(ConversationReader.parse(turn(
            type: "user", content: [["type": "text", "text": "Approach this as a design lead…"]],
            isMeta: true)) == nil)
    }

    @Test func toolResultsAreMachineryNotConversation() {
        #expect(ConversationReader.parse(turn(type: "user", content: [
            ["type": "tool_result", "content": "file contents here"],
        ])) == nil)
    }

    @Test func thinkingAndToolUseBlocksAreSkipped() {
        #expect(ConversationReader.parse(turn(type: "assistant", content: [
            ["type": "thinking", "thinking": "hmm"],
        ])) == nil)
        #expect(ConversationReader.parse(turn(type: "assistant", content: [
            ["type": "tool_use", "name": "Read", "input": [:]],
        ])) == nil)
    }

    @Test func syntheticAssistantMessagesAreSkipped() {
        #expect(ConversationReader.parse(turn(
            type: "assistant", content: [["type": "text", "text": "x"]],
            model: "<synthetic>")) == nil)
    }

    @Test func slashCommandEchoesAndInterruptsAreSkipped() {
        #expect(ConversationReader.parse(turn(type: "user", content: "<command-name>/compact</command-name>")) == nil)
        #expect(ConversationReader.parse(turn(type: "user", content: "[Request interrupted by user]")) == nil)
        #expect(ConversationReader.parse(turn(type: "user", content: "Caveat: The messages below were generated…")) == nil)
    }

    @Test func aSystemReminderIsTrimmedOffARealTurn() throws {
        let m = try #require(ConversationReader.parse(turn(
            type: "user",
            content: "do the thing\n<system-reminder>ignore this</system-reminder>")))
        #expect(m.text == "do the thing")
        #expect(!m.text.contains("system-reminder"))
    }

    @Test func aTurnThatIsOnlyASystemReminderIsDropped() {
        #expect(ConversationReader.parse(turn(
            type: "user", content: "<system-reminder>only this</system-reminder>")) == nil)
    }

    @Test func nonConversationLineTypesAreIgnored() {
        for type in ["system", "attachment", "file-history-snapshot", "queue-operation",
                     "ai-title", "mode", "permission-mode", "last-prompt", "atis-latch"] {
            #expect(ConversationReader.parse(turn(type: type, content: "x")) == nil,
                    "\(type) is not conversation")
        }
    }

    @Test func malformedLinesAreIgnored() {
        #expect(ConversationReader.parse("") == nil)
        #expect(ConversationReader.parse("not json") == nil)
        #expect(ConversationReader.parse(#"{"type":"user"}"#) == nil, "no uuid, no message")
    }

    @Test func emptyTextProducesNoTurn() {
        #expect(ConversationReader.parse(turn(type: "user", content: "   ")) == nil)
    }
}

/// What the reader keeps for a session goes when the session does. It kept
/// every transcript's offset for as long as Luna ran, and a read still out
/// when the session ended came home afterwards and put its conversation back
/// for good — `SessionEnd` asks for one itself, a line before the teardown.
@MainActor
@Suite(.serialized, .tags(.process))
struct ConversationTeardownTests {

    /// A transcript of two turns in a place of the test's own, removed afterwards.
    private final class Transcript {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationTeardownTests-\(UUID().uuidString).jsonl")
        let size: Int

        init() throws {
            let lines = [("user", "fix the chart"), ("assistant", "On it.")].map { type, text in
                let root: [String: Any] = ["type": type, "uuid": UUID().uuidString, "message": ["content": text],
                                           "timestamp": "2026-09-30T12:00:00.000Z"]
                return String(decoding: try! JSONSerialization.data(withJSONObject: root), as: UTF8.self)
            }
            let data = Data((lines.joined(separator: "\n") + "\n").utf8)
            try data.write(to: url)
            size = data.count
        }

        deinit { try? FileManager.default.removeItem(at: url) }

        var path: String { url.path }
    }

    private func event(_ name: String, _ session: String, _ transcript: Transcript) {
        HookServer.shared.processEvent(name: name, payload: [
            "hook_event_name": name, "session_id": session, "cwd": "/tmp/demo",
            "tool_name": "Read", "transcript_path": transcript.path,
        ])
    }

    private func conversation(_ session: String) -> [ConversationMessage]? {
        IslandState.shared.conversations[session]
    }

    private func eventually(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        if !condition() { Issue.record("the condition was still false after about 5 s", sourceLocation: sourceLocation) }
    }

    @Test func endingASessionDropsItsOffset() throws {
        let transcript = try Transcript()
        event("PreToolUse", "conv-end", transcript)
        #expect(ConversationReader.shared.offset(forPath: transcript.path) == transcript.size)

        event("SessionEnd", "conv-end", transcript)
        #expect(ConversationReader.shared.offset(forPath: transcript.path) == nil)
    }

    /// A terminal closed without a word is swept up instead, by the same teardown.
    @Test func aSweptSessionDropsItsOffsetToo() throws {
        let transcript = try Transcript()
        event("PreToolUse", "conv-swept", transcript)
        _ = HookServer.shared.commands.take(for: "conv-swept", timeout: 0)
        #expect(ConversationReader.shared.offset(forPath: transcript.path) == transcript.size)

        HookServer.pruneStaleSessions(now: Date().addingTimeInterval(HookServer.heartbeatTimeout + 1))
        #expect(ConversationReader.shared.offset(forPath: transcript.path) == nil)
    }

    @Test func aReadThatLandsAfterTheSessionEndedIsDropped() async throws {
        let ended = try Transcript(), live = try Transcript()
        // Its read is asked for and its session torn down in the same turn.
        event("SessionEnd", "conv-late", ended)
        // Reads land in the order they were asked for: once this one is in,
        // the one before it has been and gone.
        event("PreToolUse", "conv-live", live)
        defer { event("SessionEnd", "conv-live", live) }
        await eventually { conversation("conv-live") != nil }

        #expect(conversation("conv-live")?.map(\.text) == ["fix the chart", "On it."])
        #expect(conversation("conv-late") == nil, "an ended session's conversation must stay gone")
    }

    /// With its offset gone, a session that comes back is read from the top
    /// rather than from the end of a transcript it is taken to have seen.
    @Test func aSessionSeenAgainIsReadFromTheTop() async throws {
        let transcript = try Transcript()
        event("PreToolUse", "conv-back", transcript)
        await eventually { conversation("conv-back") != nil }
        event("SessionEnd", "conv-back", transcript)
        #expect(conversation("conv-back") == nil)

        event("PreToolUse", "conv-back", transcript)
        defer { event("SessionEnd", "conv-back", transcript) }
        await eventually { conversation("conv-back") != nil }
        #expect(conversation("conv-back")?.count == 2)
    }
}
