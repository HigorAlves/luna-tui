import Foundation
import Testing
@testable import LunaMachine

private final class Script: MachineTransport, @unchecked Sendable {
    var answers: [String: (Int, String)] = [:]
    var fails: URLError.Code?
    var headersNeverCome = false
    var slow: Duration?
    private(set) var requests: [URLRequest] = []
    private let lock = NSLock()

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { requests.append(request) }
        if let slow { try await Task.sleep(for: slow) }
        if let fails { throw URLError(fails) }
        let (status, body) = answers["\(request.httpMethod ?? "") \(request.url!.path())"] ?? (200, "{}")
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        if headersNeverCome { try await Task.sleep(for: .seconds(30)) }
        return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, AsyncThrowingStream { $0.finish() })
    }
}

private func client(_ script: Script, headers: Duration = .seconds(15)) -> MachineClient {
    var c = MachineClient(transport: script, tokenPath: "/tmp/token", token: { "t" })
    c.headerTimeout = headers
    return c
}

private let aTask = #"{"id":"t1","title":"r","state":"reviewing","route":"review","updatedAt":"x"}"#

@Suite struct MachineRoutesTests {
    @Test func aPlusInAQueryIsSentAsAPlus() async throws {
        let s = Script()
        s.answers["GET /github/prs/lookup"] = (200, #"{"pr":null}"#)
        _ = try await client(s).lookup(repo: "o/a", branch: "a+b")
        #expect(s.requests.last?.url?.absoluteString == "http://127.0.0.1:4318/github/prs/lookup?branch=a%2Bb&repo=o/a")
    }

    @Test func aWriteWaitsLongAndATimeoutIsNoAnswerYetNotAMachineThatIsOff() async throws {
        let s = Script()
        s.answers["POST /github/prs/o/a/1/actions"] = (201, aTask)
        s.answers["GET /github/prs"] = (200, #"{"prs":[],"polledAt":null,"error":null}"#)
        s.answers["POST /github/prs/refresh"] = (200, #"{"prs":[],"polledAt":null,"error":null}"#)
        let c = client(s)
        try await c.merge(repo: "o/a", number: 1)
        try await c.close(repo: "o/a", number: 1)
        _ = try await c.startTask(repo: "o/a", number: 1, route: .review)
        _ = try await c.refreshPRs()
        _ = try await c.prs()
        #expect(s.requests.map(\.timeoutInterval) == [180, 180, 180, 180, 30])
        s.fails = .timedOut
        do { try await c.merge(repo: "o/a", number: 1); Issue.record("no error") }
        catch let error as MachineError {
            #expect(error.message == "The Harness hasn't answered yet. It may still be doing it: look at the list before trying again.")
        }
        s.fails = .cannotConnectToHost
        do { try await c.merge(repo: "o/a", number: 1); Issue.record("no error") }
        catch let error as MachineError { #expect(error.message.contains("isn't running")) }
    }

    @Test func theStreamGivesUpWhenItsHeadersNeverCome() async throws {
        let s = Script()
        s.headersNeverCome = true
        await #expect { _ = try await client(s, headers: .milliseconds(50)).events() } throws: {
            if case MachineError.unreachable = $0 { true } else { false }
        }
    }

    @Test func theTasksMayHaveAShorterLimitOfTheirOwn() async throws {
        let s = Script()
        s.answers["GET /tasks"] = (200, "[\(aTask)]")
        s.slow = .milliseconds(200)
        await #expect(throws: MachineError.noAnswer) { try await client(s).tasks(within: .milliseconds(30)) }
        #expect(try await client(s).tasks(within: .seconds(5)).tasks.count == 1)
        s.slow = nil
        s.fails = .cannotConnectToHost
        await #expect { try await client(s).tasks(within: .seconds(5)) } throws: {
            if case MachineError.unreachable = $0 { true } else { false }
        }
    }

    /// A machine that doesn't say whether a stage runs isn't one saying it doesn't.
    @Test func whetherAStageRunsMayBeUnknown() throws {
        let read = { (extra: String) in try JSONDecoder().decode(MachineTask.self, from: Data(#"{"id":"t","title":"r","state":"reviewing","route":"review","updatedAt":"x"\#(extra)}"#.utf8)).running }
        #expect(try read(#","running":true"#) == true)
        #expect(try read(#","running":false"#) == false)
        #expect(try read("") == nil)
        #expect(try read(#","running":"yes""#) == nil)
    }

    @Test func readsTasksOneByOneAndAllNamingTheOnesItCantRead() async throws {
        let s = Script()
        s.answers["GET /tasks"] = (200, #"[\#(aTask),{"id":"bad","title":3}]"#)
        s.answers["GET /tasks/t1"] = (200, #"{"task":\#(aTask),"stageRuns":[]}"#)
        let all = try await client(s).tasks()
        #expect(all.tasks.map(\.id) == ["t1"] && all.unreadable == ["bad"])
        #expect(try await client(s).task("t1").id == "t1")
    }

    @Test func readsTheReviewTheMachineApprovedFromTheTasksApprovals() async throws {
        let s = Script()
        let approval = { (kind: String, decision: String, body: String) in
            #"{"id":"a","kind":"\#(kind)","decision":\#(decision),"requested":{"actions":[{"kind":"pr_review_post","payload":{"event":"COMMENT","body":"\#(body)","comments":[]}}]}}"#
        }
        let stuck = #"{"id":"t1","title":"r","state":"escalated","resumeTo":"shipping","route":"review","updatedAt":"x"}"#
        s.answers["GET /tasks/t1"] = (200, #"{"task":\#(stuck),"approvals":[\#(approval("awaiting_ship", #""approved""#, "first")),\#(approval("awaiting_ship", #""approved""#, "second")),\#(approval("awaiting_ship", "null", "open")),{"id":"e","kind":"escalated","decision":null,"requested":{}}]}"#)
        #expect(try await client(s).task("t1").retryPostsReview)
        // The one the machine posts: the newest approved.
        #expect(try await client(s).approvedReview(task: "t1")?.body == "second")
        s.answers["GET /tasks/t1"] = (200, #"{"task":\#(stuck),"approvals":[]}"#)
        #expect(try await client(s).approvedReview(task: "t1") == nil)
        s.answers["GET /tasks/t1"] = (200, #"{"task":\#(stuck),"approvals":[{"kind":"awaiting_ship","decision":"approved","requested":{"actions":[{}]}}]}"#)
        #expect(try await client(s).approvedReview(task: "t1")?.unreadable == ["review"])
    }

    @Test func sendsTheGateItAnswersAndTheStuckTasksRoutes() async throws {
        let s = Script()
        for path in ["decision", "resume", "abort", "archive"] { s.answers["POST /tasks/t1/\(path)"] = (200, aTask) }
        let c = client(s)
        _ = try await c.decide(task: "t1", .approved, gate: "g1")
        _ = try await c.decide(task: "t1", .sentBack, comment: "look at the lock")
        _ = try await c.resume(task: "t1")
        _ = try await c.abort(task: "t1")
        _ = try await c.archive(task: "t1", reason: "rejected")
        let bodies = try s.requests.map { try JSONDecoder().decode([String: String].self, from: $0.httpBody ?? Data()) }
        #expect(bodies == [["decision": "approved", "gate": "g1"], ["decision": "sent_back", "comment": "look at the lock"], [:], [:], ["reason": "rejected"]])
        #expect(s.requests.map { $0.url!.path() } == ["/tasks/t1/decision", "/tasks/t1/decision", "/tasks/t1/resume", "/tasks/t1/abort", "/tasks/t1/archive"])
    }

    @Test func aDeletedTaskIsHeardAndAMessageItCantReadNamesItsTypeAndIdOnly() {
        #expect(StreamMessage.read(ServerSentEvent(event: "task.deleted", data: #"{"type":"task.deleted","id":"t1","seq":4}"#)) == .taskDeleted("t1", seq: 4))
        #expect(StreamMessage.read(ServerSentEvent(event: "task.updated", data: #"{"task":{"id":"t1","title":"secret words","state":5}}"#))
                == .unreadable(event: "task.updated", id: "t1", seq: nil))
        #expect(StreamMessage.read(ServerSentEvent(event: "github.prs", data: "not json")) == .unreadable(event: "github.prs", id: nil, seq: nil))
        #expect(StreamMessage.read(ServerSentEvent(event: "slack.items", data: "{}")) == .other("slack.items"))
    }
}
