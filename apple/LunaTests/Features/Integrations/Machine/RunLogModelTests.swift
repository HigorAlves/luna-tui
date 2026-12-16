import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// A log's stream, written by the test.
private final class LogMachine: MachineTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var stream: AsyncThrowingStream<String, Error>.Continuation?
    private var opened: [URLRequest] = []
    private var refused: Int?

    var opens: [URLRequest] { lock.withLock { opened } }
    func refuse(_ status: Int?) { lock.withLock { refused = status } }
    func send(_ event: String, _ data: String) {
        let stream = lock.withLock { self.stream }
        stream?.yield("event: \(event)"); stream?.yield("data: \(data)"); stream?.yield("")
    }
    func line(_ n: Int, _ text: String) { send("line", #"{"n":\#(n),"at":null,"text":"\#(text)"}"#) }
    func drop() { lock.withLock { stream }?.finish() }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw URLError(.badURL) }
    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        let (lines, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        let status = lock.withLock { opened.append(request); stream = continuation; return refused ?? 200 }
        return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, lines)
    }
}

@MainActor
struct RunLogModelTests {
    private let machine = LogMachine()

    private func model(cap: Int = 100, quiet: Duration = .seconds(45)) throws -> RunLogModel {
        let run = try JSONDecoder().decode(TaskRun.self, from: Data(#"{"id":"r1","stage":"implementing","engine":"claude:opus"}"#.utf8))
        let client = MachineClient(transport: machine, tokens: { _ in "t" })
        return RunLogModel(task: "t1", run: run, cap: cap, client: { client }, quiet: quiet, wait: { _ in try await Task.sleep(for: .milliseconds(2)) })
    }

    @Test func itFollowsTheLogAndGoesOnAfterTheLastLineWhenItDrops() async throws {
        let m = try model()
        m.open()
        await eventually("open") { machine.opens.count == 1 }
        #expect(machine.opens[0].url?.path() == "/tasks/t1/runs/r1/log/stream" && machine.opens[0].value(forHTTPHeaderField: "Last-Event-ID") == nil)
        machine.line(1, "one"); machine.line(2, "two")
        await eventually("two lines") { m.buffer.lines.count == 2 }
        #expect(m.state == .live && m.line == "Live · 2 lines")
        machine.drop()
        await eventually("again") { machine.opens.count == 2 }
        #expect(machine.opens[1].value(forHTTPHeaderField: "Last-Event-ID") == "2")
        machine.line(2, "two"); machine.line(3, "three"); machine.send("end", "{}")
        await eventually("ended") { m.state == .ended }
        #expect(m.buffer.lines.map(\.n) == [1, 2, 3])
        try await Task.sleep(for: .milliseconds(30))
        #expect(machine.opens.count == 2, "a run that ended isn't asked again")
        m.close()
    }

    /// Paused, nothing is followed; followed again, it goes on from there.
    @Test func pausedIsNoStreamAtAll() async throws {
        let m = try model()
        m.open()
        await eventually("open") { machine.opens.count == 1 }
        machine.line(1, "one")
        await eventually("line") { m.buffer.last == 1 }
        m.togglePause()
        #expect(m.state == .paused && m.facts.paused)
        try await Task.sleep(for: .milliseconds(30))
        #expect(machine.opens.count == 1)
        m.togglePause()
        await eventually("again") { machine.opens.count == 2 }
        #expect(machine.opens[1].value(forHTTPHeaderField: "Last-Event-ID") == "1")
        m.close()
        try await Task.sleep(for: .milliseconds(30))
        #expect(machine.opens.count == 2, "put away")
    }

    @Test func aMachineWithNoneSaysSoOnce() async throws {
        machine.refuse(404)
        let m = try model()
        m.open()
        await eventually("none") { m.state == .none("The Harness keeps no log of this run.") }
        try await Task.sleep(for: .milliseconds(30))
        #expect(machine.opens.count == 1 && m.facts.ended)
        machine.refuse(503)
        let busy = try model()
        busy.open()
        await eventually("tries again") { machine.opens.count > 3 }
        busy.close()
    }

    @Test func aQuietStreamIsBegunAgain() async throws {
        let m = try model(quiet: .milliseconds(60))
        m.open()
        await eventually("again") { machine.opens.count >= 2 }
        m.close()
    }

    @Test func aFindWalksAndTheNewestLinesAreFoundToo() async throws {
        let m = try model(cap: 3)
        m.open()
        await eventually("open") { machine.opens.count == 1 }
        machine.line(1, "error a"); machine.line(2, "b")
        await eventually("lines") { m.buffer.last == 2 }
        m.query = "error"
        #expect(m.match == 1 && m.found == "1 of 1" && !m.follows)
        machine.line(3, "error c"); machine.line(4, "d")
        await eventually("more") { m.matches == [3] }
        #expect(m.buffer.dropped == 1 && m.text == "b\nerror c\nd")
        m.walk(1)
        #expect(m.match == 3)
        m.query = "zebra"
        #expect(m.found == "Nothing found" && m.match == nil)
        m.close()
    }
}
