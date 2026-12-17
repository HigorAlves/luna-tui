import Foundation
import Testing
@testable import LunaMachine

private func json(_ id: String, seq: Int?, title: String = "r", state: String = "reviewing", route: String = "review") -> String {
    #"{"id":"\#(id)","title":"\#(title)","state":"\#(state)","route":"\#(route)","updatedAt":"x"\#(seq.map { ",\"seq\":\($0)" } ?? "")}"#
}

private func task(_ id: String = "t1", seq: Int?, title: String = "r", state: String = "reviewing", route: String = "review") -> MachineTask {
    try! JSONDecoder().decode(MachineTask.self, from: Data(json(id, seq: seq, title: title, state: state, route: route).utf8))
}

private final class Streams: MachineTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [URLRequest] = []
    var urls: [String] { lock.withLock { log.map { $0.url!.absoluteString } } }
    let body: String
    init(body: String = "{}") { self.body = body }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        lock.withLock { log.append(request) }
        return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, AsyncThrowingStream { $0.finish() })
    }
}

@Suite struct ResumeRequestTests {
    @Test func aStreamAsksForWhatCameAfterTheLastSeqAndTheFirstFromNow() async throws {
        let t = Streams()
        let client = MachineClient(transport: t, tokenPath: "/tmp/t", token: { "t" })
        _ = try await client.events()
        _ = try await client.events(since: 41)
        #expect(t.urls == ["http://127.0.0.1:4318/events", "http://127.0.0.1:4318/events?since=41"])
    }

    @Test func everyTaskMessageCarriesItsSeqReadableOrNot() throws {
        let read = { (event: String, data: String) in StreamMessage.read(ServerSentEvent(event: event, data: data)) }
        let updated = read("task.updated", #"{"type":"task.updated","task":\#(json("t1", seq: nil)),"seq":7}"#)
        guard case .taskUpdated(let heard) = updated else { Issue.record("not a task"); return }
        #expect(heard.seq == 7 && updated.seq == 7)
        #expect(read("task.deleted", #"{"id":"t1","seq":8}"#) == .taskDeleted("t1", seq: 8))
        #expect(read("task.deleted", #"{"id":"t1","seq":"eight"}"#) == .taskDeleted("t1", seq: nil))
        let lost = read("task.updated", #"{"task":{"id":"t1","title":4},"seq":9}"#)
        #expect(lost == .unreadable(event: "task.updated", id: "t1", seq: 9) && lost.seq == 9)
        #expect(read("ping", "{}").seq == nil)
    }

    @Test func theListSaysItsNewestSeqUnreadableOnesIncluded() async throws {
        let list = { (body: String) in try await MachineClient(transport: Streams(body: body), tokenPath: "/tmp/t", token: { "t" }).tasks() }
        #expect(try await list("[\(json("a", seq: 3)),\(json("b", seq: 9, route: "feature"))]").newest == 9)
        #expect(try await list(#"[\#(json("a", seq: 3)),{"id":"bad","seq":12}]"#).newest == 12)
        // One that says none: the newest isn't known.
        #expect(try await list(#"[\#(json("a", seq: 3)),{"id":"bad"}]"#).newest == nil)
        #expect(try await list("[\(json("a", seq: nil))]").newest == nil)
        #expect(try await list("[]").newest == 0)
    }
}

@Suite struct StreamCursorTests {
    @Test func theFirstStreamResumesFromTheListJustRead() {
        let c = StreamCursor()
        #expect(c.since(newest: 12) == 12)
        // A list whose newest isn't known: from now.
        #expect(c.since(newest: nil) == nil)
    }

    @Test func aReplayedStreamMovesItInSeqOrderDeletesIncluded() {
        var c = StreamCursor()
        c.opened(since: 3)
        c.heard(.taskUpdated(task(seq: 5)))
        c.heard(.ping)
        #expect(c.since(newest: 90) == 5)
        c.heard(.unreadable(event: "task.updated", id: "t", seq: 6))
        c.heard(.taskDeleted("t1", seq: 9))
        #expect(c.since(newest: 90) == 9)
        // The newest task was the one deleted: asked from the list's newest, hearing the delete again.
        #expect(c.since(newest: 7) == 7)
        c.forget()
        #expect(c.since(newest: 90) == 90)
    }

    /// Without `since` the machine sends as its bus does, not in seq order: 8 may come before 7, and
    /// a stream dropped between the two must not resume past 7.
    @Test func aStreamFromNowNeverMovesIt() {
        var c = StreamCursor()
        c.opened(since: 4)
        c.heard(.taskUpdated(task(seq: 5)))
        c.opened(since: nil)
        c.heard(.taskUpdated(task(seq: 8)))
        #expect(c.since(newest: 90) == 5)
    }

    /// A machine whose database started over counts from 1 again: never asked past its last number.
    @Test func aMachineThatStartedOverIsAskedFromItsOwnNewest() {
        var c = StreamCursor()
        c.opened(since: 88)
        c.heard(.taskUpdated(task(seq: 90)))
        #expect(c.since(newest: 2) == 2)
        c.opened(since: 2)
        c.heard(.taskUpdated(task(seq: 3)))
        #expect(c.since(newest: 40) == 3)
        #expect(c.since(newest: 0) == 0)
    }
}

@Suite struct TaskBookTests {
    @Test func anOlderTaskNeverReplacesTheOneHeld() {
        var book = TaskBook()
        book.keep(task(seq: 5, title: "five"))
        book.keep(task(seq: 4, title: "four"))
        #expect(book.tasks["t1"]?.title == "five")
        // The same seq is the same task with its clocks read again.
        book.keep(task(seq: 5, title: "again"))
        #expect(book.tasks["t1"]?.title == "again")
        book.keep(task(seq: 6, title: "six"))
        #expect(book.tasks["t1"]?.title == "six")
        // A machine that says none is taken at its word.
        book.keep(task(seq: nil, title: "none"))
        #expect(book.tasks["t1"]?.title == "none")
    }

    @Test func whatLeftDoesntComeBackFromALateAnswer() {
        var book = TaskBook()
        book.keep(task(seq: 5))
        book.keep(task(seq: 7, state: "archived"))
        #expect(book.tasks.isEmpty)
        book.keep(task(seq: 6))
        #expect(book.tasks.isEmpty)
        // A closed one reopened is newer.
        book.keep(task(seq: 8))
        #expect(book.tasks["t1"]?.seq == 8)
        book.drop("t1", seq: 9)
        book.keep(task(seq: 8))
        #expect(book.tasks.isEmpty)
        book.keep(task("t2", seq: 10))
        book.drop("t2", seq: 4)
        #expect(book.tasks.keys.sorted() == ["t2"])
        book.drop("t2", seq: nil)
        #expect(book.tasks.isEmpty)
    }

    @Test func onlyPRTasksAreHeld() {
        var book = TaskBook()
        book.keep(task("f", seq: 1, route: "feature"))
        #expect(book.tasks.isEmpty)
    }

    @Test func aListReplacesWhatIsHeldButNotWhatCameAfterItWasAsked() {
        var book = TaskBook()
        book.keep(task("gone", seq: 1))
        book.keep(task("stays", seq: 2, title: "old"))
        book.keep(task("answered", seq: 3))
        book.keep(task("deleted", seq: 4))
        let asked = book.mark
        book.keep(task("answered", seq: 9, title: "newer"))
        book.keep(task("started", seq: 10))
        book.drop("deleted", seq: 11)
        book.adopt([task("stays", seq: 2, title: "list"), task("answered", seq: 3), task("deleted", seq: 4), task("new", seq: 5)], askedAt: asked)
        #expect(book.tasks.keys.sorted() == ["answered", "new", "started", "stays"])
        #expect(book.tasks["answered"]?.title == "newer" && book.tasks["stays"]?.title == "list")
    }

    /// The list is the machine's word: one whose count started over isn't held to the numbers before.
    @Test func aListWithLowerNumbersIsStillTheMachinesWord() {
        var book = TaskBook()
        book.keep(task(seq: 90, title: "before"))
        book.adopt([task(seq: 2, title: "after")], askedAt: book.mark)
        #expect(book.tasks["t1"]?.title == "after")
        book.keep(task(seq: 3, title: "live"))
        #expect(book.tasks["t1"]?.title == "live")
    }

    @Test func forgettingHoldsNothingAndRefusesNothing() {
        var book = TaskBook()
        book.keep(task(seq: 5))
        book.drop("t2", seq: 9)
        book.forget()
        #expect(book.tasks.isEmpty)
        book.keep(task("t2", seq: 1))
        #expect(book.tasks.keys.sorted() == ["t2"])
    }
}
