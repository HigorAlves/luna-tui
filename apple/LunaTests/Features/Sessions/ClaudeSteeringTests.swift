import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// A message sent while Claude works joins the turn under way: written at
/// once, delivered when Claude echoes it (`--replay-user-messages`), as
/// verified on 2.1.308 (the echo came after the tool result, one `result`).
struct ClaudeSteeringTests {
    private let initAnswer: [String: Any] = ["type": "control_response", "response": [
        "subtype": "success", "request_id": ClaudeFrames.initId, "response": [:]]]

    private func echo(_ text: String) -> [String: Any] {
        ["type": "user", "isReplay": true, "message": ["role": "user", "content": text]]
    }

    private let result: [String: Any] = ["type": "result", "subtype": "success", "session_id": "s", "total_cost_usd": 0.01]

    @Test func aSteerBeforeClaudeAnswersWaitsForThePrompt() throws {
        var p = ClaudeProtocol(prompt: "first", sessionId: "s")
        let id = UUID()
        #expect(p.steer("second", id: id).isEmpty, "nothing goes before initialize is answered")
        let writes = try p.receive(initAnswer).writes
        #expect(writes.compactMap { ($0.json["message"] as? [String: Any])?["content"] as? String } == ["first", "second"])
    }

    @Test func aSteerDuringTheTurnIsWrittenAtOnce() throws {
        var p = ClaudeProtocol(prompt: "first", sessionId: "s")
        _ = try p.receive(initAnswer)
        let writes = p.steer("also banana", id: UUID())
        #expect(writes.count == 1 && writes.first?.type == "user")
        #expect(writes.first?.json["session_id"] as? String == "s")
    }

    @Test func itIsDeliveredWhenClaudeEchoesIt() throws {
        var p = ClaudeProtocol(prompt: "first", sessionId: "s")
        _ = try p.receive(initAnswer)
        let id = UUID()
        _ = p.steer("also banana", id: id)
        #expect(try p.receive(echo("first")).events.isEmpty, "the opening prompt's own echo")
        #expect(try p.receive(echo("also banana")).events == [.steer(id: id, delivered: true)])
        let end = try p.receive(result)
        #expect(end.done)
    }

    @Test func aResultBeforeTheEchoDoesNotEndTheRun() throws {
        var p = ClaudeProtocol(prompt: "first", sessionId: "s")
        _ = try p.receive(initAnswer)
        _ = try p.receive(echo("first"))
        let id = UUID()
        _ = p.steer("late", id: id)
        let early = try p.receive(result)
        #expect(!early.done, "Claude starts another turn for it in this process")
        #expect(!early.events.contains { if case .turnEnded = $0 { true } else { false } })
        _ = try p.receive(echo("late"))
        #expect(try p.receive(result).done)
    }

    @Test func whatWasNeverEchoedIsReported() throws {
        var p = ClaudeProtocol(prompt: "first", sessionId: "s")
        _ = try p.receive(initAnswer)
        let a = UUID(), b = UUID()
        _ = p.steer("one", id: a)
        _ = p.steer("two", id: b)
        _ = try p.receive(echo("first"))
        _ = try p.receive(echo("one"))
        #expect(p.undelivered() == [b])
        #expect(p.undelivered().isEmpty, "said once")
    }

    @Test func anEchoNotMatchingAnyTextDeliversTheOldest() throws {
        var p = ClaudeProtocol(prompt: "first", sessionId: "s")
        _ = try p.receive(initAnswer)
        _ = try p.receive(echo("first"))
        let a = UUID()
        _ = p.steer("with an image", id: a)
        #expect(try p.receive(echo("with an image [attached]")).events == [.steer(id: a, delivered: true)])
    }
}
