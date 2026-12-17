import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Copy a reply, the last reply (⌘⇧C) or the last code block (⌘⇧;), and what a code block's header says.
struct ReplyTextTests {
    private let reply = """
    The **held** request lets go.

    ```swift HookServer.swift:413
    guard let h = held.removeValue(forKey: id) else { return }
    ```

    And the test:

    ```
    xcodebuild test
    ```
    """

    @Test func aRepliesMarkdownCopyIsItsSource() {
        let m = AgentMessage(role: .assistant, text: reply)
        #expect(ReplyText.markdown(m) == reply)
        #expect(ReplyText.plain("The **held** request, `id` and [docs](https://x.y).") == "The held request, id and docs.")
    }

    @Test func theLastReplyIsTheNewestAnswerOfAFinishedTurn() {
        let a = AgentMessage(role: .assistant, text: "first")
        let b = AgentMessage(role: .assistant, text: "second")
        let thread = [AgentMessage(role: .user, text: "one"), a, AgentMessage(role: .user, text: "two"),
                      AgentMessage(role: .assistant, text: "Looking."), b]
        #expect(ReplyText.lastReply(thread, busy: false)?.id == b.id)
        #expect(ReplyText.lastReply(thread, busy: true)?.id == a.id, "the turn under way isn't finished")
        let queued = thread + [AgentMessage(role: .user, text: "later", waiting: .queued)]
        #expect(ReplyText.lastReply(queued, busy: false)?.id == b.id, "a message waiting isn't a turn yet")
        #expect(ReplyText.lastReply([AgentMessage(role: .user, text: "one")], busy: true) == nil)
    }

    @Test func theLastCodeBlockIsTheLastFencesBody() {
        #expect(ReplyText.lastCodeBlock(reply) == "xcodebuild test")
        #expect(ReplyText.lastCodeBlock("no code here") == nil)
        let thread = [AgentMessage(role: .user, text: "one"), AgentMessage(role: .assistant, text: reply),
                      AgentMessage(role: .user, text: "two"), AgentMessage(role: .assistant, text: "Done, no code.")]
        #expect(ReplyText.lastCodeBlock(thread, busy: false) == "xcodebuild test", "the newest reply that has one")
    }

    @Test func aFenceNamesItsLanguageAndFile() {
        #expect(ReplyText.fence("swift HookServer.swift:413") == .init(language: "swift", location: "HookServer.swift:413"))
        #expect(ReplyText.fence("swift") == .init(language: "swift", location: nil))
        #expect(ReplyText.fence("Sources/App.swift:12-20") == .init(language: nil, location: "Sources/App.swift:12-20"))
        #expect(ReplyText.fence("ts title=\"api.ts\"") == .init(language: "ts", location: nil))
        #expect(ReplyText.fence(nil) == .init(language: nil, location: nil))
        #expect(ReplyText.fence("swift HookServer.swift:413").header == "swift · HookServer.swift:413")
    }

    @Test func aReplyShowsItsTime() {
        #expect(ReplyText.time(nil) == nil)
        #expect(ReplyText.time(Date()) != nil)
    }
}
