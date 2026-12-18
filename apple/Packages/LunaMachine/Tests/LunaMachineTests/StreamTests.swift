import Foundation
import Testing
@testable import LunaMachine

private func fixture(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try String(contentsOf: url, encoding: .utf8)
}

@Suite struct ServerSentEventParserTests {
    @Test func joinsDataLinesAndDispatchesOnAnEmptyLine() {
        var parser = ServerSentEventParser()
        #expect(parser.feed("event: github.prs") == nil)
        #expect(parser.feed("id: 7") == nil)
        #expect(parser.feed("data: {\"a\":") == nil)
        #expect(parser.feed("data:1}") == nil)
        #expect(parser.feed("") == ServerSentEvent(event: "github.prs", data: "{\"a\":\n1}", id: "7"))
    }

    @Test func ignoresCommentsAndAnEventWithNoDataAndNamesAnUnnamedOneMessage() {
        var parser = ServerSentEventParser()
        #expect(parser.feed(": keep-alive") == nil)
        #expect(parser.feed("event: ping") == nil)
        #expect(parser.feed("") == nil)
        #expect(parser.feed("data: x") == nil)
        #expect(parser.feed("") == ServerSentEvent(event: "message", data: "x"))
    }
}

@Suite struct StreamMessageTests {
    @Test func readsTheInboxWithTheMachinesRulesAndAnUnknownSplitAsUnknown() throws {
        let message = StreamMessage.read(ServerSentEvent(event: "github.prs", data: "{\"type\":\"github.prs\",\"snapshot\":\(try fixture("prs"))}"))
        guard case .githubPRs(let snapshot) = message else { Issue.record("not an inbox: \(message)"); return }
        #expect(snapshot.prs.map(\.split) == [.ciFailed, .unknown])
        #expect(snapshot.digest == "1 of your PRs has failing checks")
        let mine = snapshot.prs[0]
        #expect(mine.id == "acme/web#28")
        #expect(mine.task?.isWatching == true)
        #expect(mine.action(.merge)?.reason == "a check is red")
        #expect(mine.action(.ciFix)?.allowed == true)
        // A machine older than the menu sends none: the PR still reads.
        #expect(snapshot.prs[1].actions == nil && snapshot.prs[1].createdAt == nil)
        #expect(snapshot.clones?.first?.state == .cloning)
    }

    @Test func readsAReviewTaskWithTheVerdictItsGateWouldPost() throws {
        let message = StreamMessage.read(ServerSentEvent(event: "task.updated", data: try fixture("review-task")))
        guard case .taskUpdated(let task) = message else { Issue.record("not a task: \(message)"); return }
        #expect(task.waitingOnYou && task.isPRTask)
        #expect(task.pullRequestID == "acme/api#212")
        #expect(task.gate?.review == ReviewDraft(event: .requestChanges, body: "Restart a crashed host on adoption.",
                                                 comments: [.init(path: "warm_pool.rs", line: 42, side: "RIGHT", body: "A host that died is handed out again.", unsure: true)]))
    }

    @Test func readsActivityAndLeavesEverythingElseAsOtherWithoutStopping() {
        let activity = StreamMessage.read(ServerSentEvent(event: "github.activity", data: #"{"type":"github.activity","activity":[{"kind":"checks_failed","repo":"o/a","number":1,"title":"t","url":"u","at":"2026-11-27T10:00:00Z"}]}"#))
        #expect(activity == .githubActivity([PrActivity(kind: .checksFailed, repo: "o/a", number: 1, title: "t", url: "u", at: "2026-11-27T10:00:00Z")]))
        #expect(StreamMessage.read(ServerSentEvent(event: "murals.items", data: "{}")) == .other("murals.items"))
        #expect(StreamMessage.read(ServerSentEvent(event: "github.prs", data: "not json")) == .unreadable(event: "github.prs", id: nil, seq: nil))
        #expect(StreamMessage.read(ServerSentEvent(event: "ready", data: "{}")) == .ready)
        #expect(StreamMessage.read(ServerSentEvent(event: "ping", data: "{}")) == .ping)
    }
}
