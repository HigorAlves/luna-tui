import Foundation
import Testing
@testable import LunaMachine

private func read<T: Decodable>(_ json: String, as type: T.Type = T.self) throws -> T { try JSONDecoder().decode(T.self, from: Data(json.utf8)) }

/// The inbox as the backend's `InboxView` answers it, one item of each kind.
enum InboxFixture {
    static let item = #"{"key":"task:t1","kind":"ticket","taskId":"t1","split":"approve","title":"Resume sessions","why":"approve plan","since":"2026-12-01T10:00:00.000Z","overdue":true,"priority":"P1","gate":{"id":"g1","auto":{"at":"2026-12-01T12:00:00.000Z","action":"suggestion","attempt":1,"of":2},"autoOff":null,"together":true},"actions":[{"id":"approve","allowed":true,"reason":null,"confirm":null},{"id":"reject","allowed":false,"reason":"No gate is open.","confirm":null}],"rev":3,"seenAt":null,"snoozedUntil":null,"doneAt":null}"#
    static let pr = #"{"key":"pr:acme/app#7","kind":"pr","taskId":null,"split":"pr","title":"acme/app#7 Fix","why":"CI failed","since":"2026-12-01T09:00:00.000Z","overdue":false,"priority":null,"gate":null,"actions":[],"rev":0,"seenAt":"2026-12-01T09:30:00.000Z","snoozedUntil":null,"doneAt":null}"#
    static let jira = #"{"key":"jira:acme.atlassian.net:PLAT-1","kind":"jira","taskId":null,"split":"review","title":"PLAT-1 Crash","why":"beta crashes","since":"2026-12-01T08:00:00Z","overdue":true,"priority":"P0","gate":null,"actions":[],"rev":0,"seenAt":null,"snoozedUntil":null,"doneAt":null}"#
    static let base = #"{"key":"base:acme/app:base","kind":"base","taskId":null,"split":"machine","title":"acme/app","why":"node:22 waits for approval","since":"2026-12-01T07:00:00.000Z","overdue":false,"priority":null,"gate":null,"actions":[{"id":"approve","allowed":true,"reason":null,"confirm":null}],"rev":0,"seenAt":null,"snoozedUntil":null,"doneAt":null}"#
    static let view = #"{"items":[\#(base),\#(jira),\#(pr),\#(item),{"key":"new:1","kind":"later","split":"soon","title":"x","why":"y","since":"2026-12-01T11:00:00.000Z","rev":0},{"kind":"pr"}],"counts":{"all":4,"approve":1,"review":1,"failed":0,"stale":0,"pr":1,"machine":1},"seq":12}"#
}

@Suite struct InboxWireTests {
    private func item(_ json: String) throws -> MachineInbox.Item { try read(json) }

    @Test func everyKindReadsAndOneOfNoTicketHasNone() throws {
        let inbox: MachineInbox = try read(InboxFixture.view)
        #expect(inbox.items.map(\.kind) == [.base, .jira, .pr, .ticket, .unknown] && inbox.unreadable == 1)
        #expect(inbox.items.map(\.taskId) == [nil, nil, nil, "t1", nil])
        #expect(inbox.items.map(\.id) == ["base:acme/app:base", "jira:acme.atlassian.net:PLAT-1", "pr:acme/app#7", "task:t1", "new:1"])
        let ticket = inbox.items[3]
        #expect(ticket.gate?.id == "g1" && ticket.gate?.together == true && ticket.gate?.autoAt == MachineDate.read("2026-12-01T12:00:00.000Z"))
        #expect(ticket.overdue && ticket.priority == .p1 && ticket.rev == 3 && ticket.action("reject")?.reason == "No gate is open.")
        #expect(inbox.items[1].since == MachineDate.read("2026-12-01T08:00:00Z") && inbox.items[2].seenAt != nil)
        #expect(inbox.count(.review) == 1 && inbox.seq == 12)
    }

    /// A key holds a "/" and a "#": it is one part of the path, and the rev is the header's.
    @Test func aMarkNamesItsItemAndItsRev() async throws {
        let wire = Wire(200, InboxFixture.pr)
        let until = Date(timeIntervalSince1970: 1_800_000_000)
        _ = try await wire.client.markInbox("pr:acme/app#7", rev: 4, .snooze(until: until))
        #expect(wire.last?.httpMethod == "PATCH" && wire.last?.url?.absoluteString.hasSuffix("/inbox/pr:acme%2Fapp%237") == true)
        #expect(wire.last?.value(forHTTPHeaderField: "If-Match") == "4")
        #expect(wire.lastBody == ["snoozedUntil": .string(MachineDate.text(until))])
        _ = try await wire.client.markInbox("pr:acme/app#7", rev: 4, .wake)
        #expect(wire.lastBody == ["snoozedUntil": .null])
        _ = try await wire.client.markInbox("pr:acme/app#7", rev: 4, .done(true))
        #expect(wire.lastBody == ["done": .bool(true)])
        _ = try await wire.client.markInbox("pr:acme/app#7", rev: 4, .seen)
        #expect(wire.lastBody == ["seen": .bool(true)])
    }

    @Test func aStaleMarkHasTheItemAsItIs() async throws {
        let wire = Wire(409, #"{"error":"stale_rev","message":"the item changed","current":\#(InboxFixture.pr)}"#)
        await #expect(performing: { _ = try await wire.client.markInbox("pr:acme/app#7", rev: 1, .seen) }, throws: { error in
            (error as? MachineError)?.current(as: MachineInbox.Item.self)?.id == "pr:acme/app#7"
        })
    }

    @Test func theNoticesAreReadFromTheLastOneHeard() async throws {
        let wire = Wire(200, #"{"notices":[]}"#)
        _ = try await wire.client.notices(after: nil)
        #expect(wire.last?.url?.query == nil)
        _ = try await wire.client.notices(after: .init(at: "2026-12-01T10:00:00.123Z", id: "n1"))
        let query = URLComponents(url: wire.last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        #expect(query.contains { $0.name == "since" && $0.value == "2026-12-01T10:00:00.123Z" } && query.contains { $0.name == "after" && $0.value == "n1" })
    }

    @Test func hiddenIsDoneOrSnoozedStill() throws {
        var snoozed = try item(InboxFixture.pr)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(!snoozed.isHidden(now))
        snoozed.snoozedUntil = now.addingTimeInterval(60)
        #expect(snoozed.isHidden(now) && !snoozed.isHidden(now.addingTimeInterval(61)))
        snoozed.snoozedUntil = nil
        snoozed.doneAt = now
        #expect(snoozed.isHidden(now))
    }
}

@Suite struct InboxBookTests {
    private let now = MachineDate.read("2026-12-01T12:00:00Z")!
    private func book() throws -> InboxBook {
        var book = InboxBook()
        let asked = book.mark
        book.adopt(try read(InboxFixture.view), askedAt: asked)
        return book
    }

    @Test func itIsOldestFirstAndKeepsTheMachinesOrderOnATie() throws {
        #expect(try book().shown(now).map(\.kind) == [.base, .jira, .pr, .ticket, .unknown])
    }

    /// A mark shows at once, and is taken back when the machine refuses it.
    @Test func aMarkShowsAtOnceAndIsTakenBack() throws {
        var book = try book()
        let key = "pr:acme/app#7"
        book.intend(.done(true), on: key, now: now)
        #expect(!book.shown(now).contains { $0.id == key })
        book.refused(key, current: nil)
        #expect(book.shown(now).contains { $0.id == key })
    }

    /// A 409 carries the item: it is adopted, rev and all, and shown as the machine has it.
    @Test func aRefusalWithTheItemIsAdopted() throws {
        var book = try book()
        let key = "pr:acme/app#7"
        book.intend(.seen, on: key, now: now)
        var theirs = book.item(key)!
        (theirs.rev, theirs.why) = (9, "Ready to merge")
        book.refused(key, current: theirs)
        #expect(book.item(key)?.rev == 9 && book.item(key)?.why == "Ready to merge")
    }

    /// A list asked before a mark landed doesn't undo it.
    @Test func aListOlderThanAMarkIsNotTaken() throws {
        var book = try book()
        let key = "pr:acme/app#7", asked = book.mark
        book.intend(.done(true), on: key, now: now)
        var done = book.item(key)!
        (done.rev, done.doneAt) = (1, now)
        book.kept(done)
        #expect(!book.adopt(try read(InboxFixture.view), askedAt: asked))
        #expect(!book.shown(now).contains { $0.id == key })
        let later = book.mark
        #expect(book.adopt(try read(InboxFixture.view), askedAt: later))
        #expect(book.shown(now).contains { $0.id == key }, "the machine lists it again: it is something else now")
    }

    /// A list read while a mark is on its way keeps the mark's look until its answer.
    @Test func aListReadMeanwhileKeepsWhatIsOnItsWay() throws {
        var book = try book()
        let key = "pr:acme/app#7"
        book.intend(.done(true), on: key, now: now)
        book.adopt(try read(InboxFixture.view), askedAt: book.mark)
        #expect(!book.shown(now).contains { $0.id == key } && book.isPending(key))
    }
}

@Suite struct NoticeLedgerTests {
    private func notice(_ id: String, _ kind: String = "needs_you", entity: String = "task", ref: String = "t1", at: String = "2026-12-01T10:00:00.000Z", seen: Bool = false) -> MachineNotice {
        try! read(#"{"id":"\#(id)","kind":"\#(kind)","ref":{"entity":"\#(entity)","id":"\#(ref)"},"at":"\#(at)","seenAt":\#(seen ? "\"x\"" : "null")}"#)
    }

    /// The first time, what already waits is heard and never said.
    @Test func theFirstStartIsSilent() {
        var ledger = NoticeLedger()
        #expect(ledger.isFirst && ledger.take([notice("a"), notice("b")]).isEmpty)
        #expect(ledger.cursor == .init(at: "2026-12-01T10:00:00.000Z", id: "b") && ledger.isFirst, "there may be more pages")
        ledger.caughtUp()
        #expect(!ledger.isFirst && ledger.take([notice("c")]).map(\.id) == ["c"])
    }

    /// A machine with nothing yet to say is caught up with too: its first notice is said.
    @Test func anEmptyFirstReadIsCaughtUp() {
        var ledger = NoticeLedger()
        #expect(ledger.take([]).isEmpty && ledger.cursor == nil)
        ledger.caughtUp()
        #expect(ledger.take([notice("a")]).map(\.id) == ["a"])
    }

    @Test func eachIsSaidOnceAndOneSeenElsewhereNever() {
        var ledger = NoticeLedger()
        ledger.caughtUp()
        #expect(ledger.take([notice("a"), notice("b", seen: true), notice("z", "from_the_future")]).map(\.id) == ["a"])
        #expect(ledger.take([notice("a"), notice("c", ref: "t2")]).map(\.id) == ["c"])
        let kept = try! JSONDecoder().decode(NoticeLedger.self, from: JSONEncoder().encode(ledger))
        var again = kept
        #expect(kept == ledger && again.take([notice("c", ref: "t2")]).isEmpty, "a relaunch says nothing twice")
    }

    /// Several about one thing are one line: the one that presses most.
    @Test func severalAboutOneItemAreOne() {
        let found = NoticeLedger.oneEach([notice("a", "gate_overdue"), notice("b", "escalated"), notice("c", "pr", entity: "pr", ref: "acme/app#7")])
        #expect(found.map(\.id) == ["b", "c"] && found.map(\.itemKey) == ["task:t1", "pr:acme/app#7"])
        #expect(notice("s", "jira_moved", entity: "jira", ref: "acme.atlassian.net:PLAT-1").itemKey == "jira:acme.atlassian.net:PLAT-1")
    }

    @Test func whatItRemembersIsBounded() {
        var ledger = NoticeLedger()
        ledger.caughtUp()
        for i in 0..<2000 { _ = ledger.take([notice("n\(i)", ref: "t\(i)")]) }
        #expect(ledger.said.count == NoticeLedger.remembered && ledger.said.last == "n1999")
    }
}

@Suite struct DigestTests {
    @Test func itsLineNamesWhatChanged() throws {
        let digest: MachineDigest = try read(#"{"since":"2026-11-30T18:40:00.000Z","groups":[{"group":"shipped","taskIds":["a","b"]},{"group":"escalated","taskIds":["c"]},{"group":"needs_you","taskIds":["d","e","f"]},{"group":"closed","taskIds":[]},{"group":"mystery","taskIds":["x"]}]}"#)
        #expect(digest.line == "2 shipped · 3 need you · 1 gave up" && digest.sinceAt != nil)
        #expect(digest.ordered.map(\.group) == [.needsYou, .shipped, .escalated], "what needs you leads, as the study draws it")
        let one: MachineDigest = try read(#"{"since":null,"groups":[{"group":"needs_you","taskIds":["d"]},{"group":"closed","taskIds":["e"]}]}"#)
        #expect(one.line == "1 needs you · 1 closed")
        let none: MachineDigest = try read(#"{"since":null,"groups":[]}"#)
        #expect(none.line == nil && none.isEmpty)
    }
}
