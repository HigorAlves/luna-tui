import Foundation
import Testing
@testable import LunaMachine

/// A scripted machine: answers by "METHOD path", records every request.
private final class ScriptedTransport: MachineTransport, @unchecked Sendable {
    var answers: [String: (Int, String)] = [:]
    var streamLines: [String] = []
    var fails = false
    private(set) var requests: [URLRequest] = []
    private let lock = NSLock()

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { requests.append(request) }
        if fails { throw URLError(.cannotConnectToHost) }
        let key = "\(request.httpMethod ?? "") \(request.url!.path())"
        let (status, body) = answers[key] ?? (404, #"{"error":"not_found","message":"nothing at \#(key)"}"#)
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        lock.withLock { requests.append(request) }
        let lines = streamLines
        return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                AsyncThrowingStream { c in lines.forEach { c.yield($0) }; c.finish() })
    }
}

private func client(_ transport: ScriptedTransport, token: String? = "secret") -> MachineClient {
    MachineClient(transport: transport, tokenPath: "/tmp/token", token: { token })
}

@Suite struct MachineClientTests {
    @Test func sendsTheTokenAndReadsTheInbox() async throws {
        let t = ScriptedTransport()
        t.answers["GET /github/prs"] = (200, #"{"prs":[],"polledAt":null,"error":null}"#)
        let snapshot = try await client(t).prs()
        #expect(snapshot.prs.isEmpty)
        let request = try #require(t.requests.first)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        #expect(request.url?.absoluteString == "http://127.0.0.1:4318/github/prs")
    }

    @Test func answersARefusalInTheMachinesWords() async throws {
        let t = ScriptedTransport()
        t.answers["POST /github/prs/o/a/2/merge"] = (409, #"{"error":"not_ready","message":"o/a#2 is not ready to merge"}"#)
        await #expect(throws: MachineError.api(status: 409, code: "not_ready", message: "o/a#2 is not ready to merge")) {
            try await client(t).merge(repo: "o/a", number: 2)
        }
        t.answers["GET /github/prs"] = (401, #"{"error":"unauthorized","message":"no"}"#)
        await #expect(throws: MachineError.unauthorized) { try await client(t).prs() }
    }

    @Test func saysTheMachineIsDownOrHasNoTokenBeforeAnythingElse() async throws {
        let down = ScriptedTransport()
        down.fails = true
        await #expect { try await client(down).prs() } throws: { ($0 as? MachineError).map { if case .unreachable = $0 { true } else { false } } ?? false }
        await #expect(throws: MachineError.noToken(path: "/tmp/token")) { try await client(ScriptedTransport(), token: nil).prs() }
    }

    @Test func startsAPRTaskAndPostsItsBody() async throws {
        let t = ScriptedTransport()
        t.answers["POST /github/prs/o/a/7/actions"] = (201, #"{"id":"t9","title":"Fix CI","state":"ci_watch","route":"ci_fix","waitingOnYou":false,"spentUsd":null,"updatedAt":"x","source":null,"gate":null}"#)
        let task = try await client(t).startTask(repo: "o/a", number: 7, route: .ciFix)
        #expect(task.id == "t9")
        let body = try #require(t.requests.first?.httpBody)
        #expect(try JSONDecoder().decode([String: String].self, from: body) == ["action": "ci_fix"])
    }

    @Test func looksUpABranchAndSearchesWithQueryWords() async throws {
        let t = ScriptedTransport()
        t.answers["GET /github/prs/lookup"] = (200, #"{"pr":null}"#)
        t.answers["GET /github/search"] = (200, #"{"items":[{"number":4,"title":"Crash","url":"u","state":"open","author":null}]}"#)
        #expect(try await client(t).lookup(repo: "o/a", branch: "feat/x") == nil)
        #expect(try await client(t).search(repo: "o/a", kind: .issue, query: "crash on open").map(\.number) == [4])
        let urls = t.requests.map { $0.url!.absoluteString }
        #expect(urls == ["http://127.0.0.1:4318/github/prs/lookup?branch=feat/x&repo=o/a",
                         "http://127.0.0.1:4318/github/search?kind=issue&q=crash%20on%20open&repo=o/a"])
    }

    @Test func readsHealthEvenWhenTheMachineSaysItCannotWork() async throws {
        let t = ScriptedTransport()
        t.answers["GET /health"] = (503, #"{"ok":false,"problems":["no GitHub token"],"slots":{},"reposDir":"/Users/me/Developer"}"#)
        let health = try await client(t).health()
        #expect(!health.ok && health.problems == ["no GitHub token"] && health.reposDir == "/Users/me/Developer")
    }

    @Test func decidesAGateWithItsWord() async throws {
        let t = ScriptedTransport()
        t.answers["POST /tasks/b933/decision"] = (200, #"{"id":"b933","title":"t","state":"shipping","route":"review","waitingOnYou":false,"updatedAt":"x"}"#)
        _ = try await client(t).decide(task: "b933", .approved)
        let body = try #require(t.requests.first?.httpBody)
        #expect(String(decoding: body, as: UTF8.self).contains(#""decision":"approved""#))
    }

    @Test func turnsTheStreamIntoMessages() async throws {
        let t = ScriptedTransport()
        t.streamLines = ["event: ready", "data: {}", "", ": comment", "event: github.activity",
                         #"data: {"type":"github.activity","activity":[]}"#, "", "event: ping", "data: {}", ""]
        var got: [StreamMessage] = []
        for try await message in try await client(t).events() { got.append(message) }
        #expect(got == [.ready, .githubActivity([]), .ping])
        #expect(t.requests.first?.value(forHTTPHeaderField: "Accept") == "text/event-stream")
    }
}

@Suite struct MachineTokenTests {
    @Test func prefersTheEnvironmentThenTheFile() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        #expect(MachineToken.read(environment: [:], home: home) == nil)
        try FileManager.default.createDirectory(at: MachineToken.path(home: home).deletingLastPathComponent(), withIntermediateDirectories: true)
        try "  from-file\n".write(to: MachineToken.path(home: home), atomically: true, encoding: .utf8)
        #expect(MachineToken.read(environment: [:], home: home) == "from-file")
        #expect(MachineToken.read(environment: ["MACHINE_API_TOKEN": "from-env"], home: home) == "from-env")
    }
}
